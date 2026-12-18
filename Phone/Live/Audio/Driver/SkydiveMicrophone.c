// Fixed-format 48 kHz mono AudioServerPlugIn. In-process HAL loopback only.
// No files, network, shared memory, background daemons or hardware access.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

typedef AudioServerPlugInDriverRef Driver;
typedef AudioObjectID ID;
typedef AudioObjectPropertyAddress Address;
typedef AudioServerPlugInIOCycleInfo Cycle;
typedef AudioServerPlugInClientInfo Client;
enum { Plugin = kAudioObjectPlugInObject, Device, Mic, Feed };
enum { Hz = 48000, Period = 16384, Delay = 512, Capacity = 32768 };
#define UID CFSTR("SkydiveLiveMicrophone_UID")
#define BUNDLE CFSTR("io.github.pallavag.skydive-live.microphone")
static AudioServerPlugInDriverInterface interface;
static AudioServerPlugInDriverInterface *instance = &interface;
static AudioServerPlugInHostRef host;
static atomic_uint references = 1, clients = 0;
static atomic_bool inputEnabled = true, outputEnabled = true;
static pthread_mutex_t lifecycle = PTHREAD_MUTEX_INITIALIZER;
static atomic_ullong origin, generation;
static double ticksPerFrame;
// Each slot atomically publishes a 48-bit absolute frame and 16-bit sample.
// Empty or outdated slots always return silence, including on ring wrap.
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "Requires lock-free 64-bit operations");
static atomic_ullong ring[Capacity];

__attribute__((visibility("default")))
void *SkydiveMicrophoneCreate(CFAllocatorRef allocator, CFUUIDRef type) {
    return type && CFEqual(type, kAudioServerPlugInTypeUUID) ? &instance : NULL;
}

static ULONG retain(void *driver) { return atomic_fetch_add(&references, 1) + 1; }
static ULONG release(void *driver) {
    unsigned value = atomic_load(&references);
    while (value > 0 && !atomic_compare_exchange_weak(&references, &value, value - 1)) {}
    return value ? value - 1 : 0;
}

static HRESULT query(void *driver, REFIID uuid, LPVOID *out) {
    if (!out) return E_POINTER;
    *out = NULL;
    CFUUIDBytes unknown = CFUUIDGetUUIDBytes(IUnknownUUID);
    CFUUIDBytes plugin = CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID);
    if (memcmp(&uuid, &unknown, sizeof(uuid)) && memcmp(&uuid, &plugin, sizeof(uuid)))
        return E_NOINTERFACE;
    retain(driver);
    *out = &instance;
    return S_OK;
}

static OSStatus initialize(Driver driver, AudioServerPlugInHostRef inHost) {
    mach_timebase_info_data_t scale;
    if (mach_timebase_info(&scale) != KERN_SUCCESS || !scale.numer)
        return kAudioHardwareUnspecifiedError;
    ticksPerFrame = 1e9 * scale.denom / scale.numer / Hz;
    atomic_store(&origin, mach_absolute_time());
    host = inHost;
    return noErr;
}

static OSStatus create(Driver d, CFDictionaryRef info, const Client *client, ID *out) {
    return kAudioHardwareUnsupportedOperationError;
}
static OSStatus destroy(Driver d, ID device) { return kAudioHardwareUnsupportedOperationError; }
static OSStatus change(Driver d, ID device, UInt64 action, void *info) { return noErr; }
static OSStatus client(Driver d, ID device, const Client *who) {
    return device == Device ? noErr : kAudioHardwareBadDeviceError;
}

static const AudioStreamBasicDescription format = {
    .mSampleRate = Hz, .mFormatID = kAudioFormatLinearPCM,
    .mFormatFlags = kAudioFormatFlagsNativeFloatPacked, .mBytesPerPacket = 4,
    .mFramesPerPacket = 1, .mBytesPerFrame = 4, .mChannelsPerFrame = 1, .mBitsPerChannel = 32
};

// A single property table backs HasProperty, GetPropertyDataSize and GetPropertyData.
static OSStatus readProperty(ID id, const Address *a, UInt32 qsize, const void *qualifier,
                             UInt32 size, UInt32 *used, void *out) {
    if (!a || !used || id < Plugin || id > Feed) return kAudioHardwareBadObjectError;
    UInt32 number = 0;
    Float64 rate = Hz;
    AudioValueRange range = { Hz, Hz };
    AudioStreamRangedDescription options = { format, range };
    CFStringRef text = NULL;
    ID ids[2] = { 0, 0 };
    unsigned count = 0;
    const void *data = &number;
    *used = sizeof(number);
    switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: number = kAudioObjectClassID; break;
        case kAudioObjectPropertyClass:
            number = id == Plugin ? kAudioPlugInClassID : id == Device ? kAudioDeviceClassID : kAudioStreamClassID;
            break;
        case kAudioObjectPropertyOwner:
            number = id == Plugin ? kAudioObjectUnknown : id == Device ? Plugin : Device;
            break;
        case kAudioObjectPropertyName:
            text = id == Feed ? CFSTR("Skydive Feed") : CFSTR("Skydive Microphone");
            break;
        case kAudioObjectPropertyManufacturer: text = CFSTR("Mobile Dive"); break;
        case kAudioObjectPropertyOwnedObjects: {
            AudioClassID filter = 0;
            if (qsize == sizeof(filter) && qualifier) memcpy(&filter, qualifier, sizeof(filter));
            if (id == Plugin && (!filter || filter == kAudioDeviceClassID || filter == kAudioObjectClassID))
                ids[count++] = Device;
            if (id == Device && (!filter || filter == kAudioStreamClassID || filter == kAudioObjectClassID)) {
                if (a->mScope != kAudioObjectPropertyScopeOutput) ids[count++] = Mic;
                if (a->mScope != kAudioObjectPropertyScopeInput) ids[count++] = Feed;
            }
            data = ids; *used = count * sizeof(ID); break;
        }
        default:
            if (id == Plugin) {
                switch (a->mSelector) {
                    case kAudioPlugInPropertyBundleID: text = BUNDLE; break;
                    case kAudioPlugInPropertyResourceBundle: text = CFSTR(""); break;
                    case kAudioPlugInPropertyDeviceList: number = Device; break;
                    case kAudioPlugInPropertyTranslateUIDToDevice: {
                        CFStringRef uid = NULL;
                        if (qsize == sizeof(uid) && qualifier) memcpy(&uid, qualifier, sizeof(uid));
                        number = uid && CFEqual(uid, UID) ? Device : kAudioObjectUnknown;
                        break;
                    }
                    case kAudioPlugInPropertyBoxList:
                    case kAudioPlugInPropertyClockDeviceList: *used = 0; break;
                    case kAudioPlugInPropertyTranslateUIDToBox:
                    case kAudioPlugInPropertyTranslateUIDToClockDevice: break;
                    default: return kAudioHardwareUnknownPropertyError;
                }
            } else if (id == Device) {
                switch (a->mSelector) {
                    case kAudioDevicePropertyDeviceUID: text = UID; break;
                    case kAudioDevicePropertyModelUID: text = CFSTR("SkydiveLiveMicrophone_Model"); break;
                    case kAudioDevicePropertyTransportType: number = kAudioDeviceTransportTypeVirtual; break;
                    case kAudioDevicePropertyRelatedDevices: number = Device; break;
                    case kAudioDevicePropertyClockDomain:
                    case kAudioDevicePropertySafetyOffset:
                    case kAudioDevicePropertyIsHidden:
                    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: break;
                    case kAudioDevicePropertyDeviceIsAlive:
                    case kAudioDevicePropertyClockIsStable: number = 1; break;
                    case kAudioDevicePropertyDeviceIsRunning: number = atomic_load(&clients) > 0; break;
                    case kAudioDevicePropertyDeviceCanBeDefaultDevice:
                        number = a->mScope == kAudioObjectPropertyScopeInput;
                        break;
                    case kAudioDevicePropertyLatency:
                        number = a->mScope == kAudioObjectPropertyScopeInput ? Delay : 0;
                        break;
                    case kAudioDevicePropertyStreams:
                        if (a->mScope != kAudioObjectPropertyScopeOutput) ids[count++] = Mic;
                        if (a->mScope != kAudioObjectPropertyScopeInput) ids[count++] = Feed;
                        data = ids; *used = count * sizeof(ID); break;
                    case kAudioObjectPropertyControlList: *used = 0; break;
                    case kAudioDevicePropertyZeroTimeStampPeriod: number = Period; break;
                    case kAudioDevicePropertyNominalSampleRate: data = &rate; *used = sizeof(rate); break;
                    case kAudioDevicePropertyAvailableNominalSampleRates: data = &range; *used = sizeof(range); break;
                    default: return kAudioHardwareUnknownPropertyError;
                }
            } else {
                switch (a->mSelector) {
                    case kAudioStreamPropertyIsActive:
                        number = atomic_load(id == Mic ? &inputEnabled : &outputEnabled);
                        break;
                    case kAudioStreamPropertyDirection: number = id == Mic; break;
                    case kAudioStreamPropertyTerminalType:
                        number = id == Mic ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeLine;
                        break;
                    case kAudioStreamPropertyStartingChannel: number = 1; break;
                    case kAudioStreamPropertyLatency: break;
                    case kAudioStreamPropertyVirtualFormat:
                    case kAudioStreamPropertyPhysicalFormat: data = &format; *used = sizeof(format); break;
                    case kAudioStreamPropertyAvailableVirtualFormats:
                    case kAudioStreamPropertyAvailablePhysicalFormats: data = &options; *used = sizeof(options); break;
                    default: return kAudioHardwareUnknownPropertyError;
                }
            }
    }
    if (text) { *used = sizeof(text); data = &text; }
    if (out && *used) {
        if (size < *used) {
            if (data != ids) return kAudioHardwareBadPropertySizeError;
            *used = size - size % sizeof(ID);
        }
        if (text) CFRetain(text);
        memcpy(out, data, *used);
    }
    return noErr;
}

static Boolean has(Driver driver, ID id, pid_t pid, const Address *a) {
    UInt32 n;
    return readProperty(id, a, 0, NULL, 0, &n, NULL) == noErr;
}
static OSStatus sizeOf(Driver driver, ID id, pid_t pid, const Address *a, UInt32 n, const void *q, UInt32 *size) {
    return readProperty(id, a, n, q, 0, size, NULL);
}
static OSStatus get(Driver driver, ID id, pid_t pid, const Address *a, UInt32 n, const void *q,
                    UInt32 size, UInt32 *used, void *out) {
    return readProperty(id, a, n, q, size, used, out);
}
static OSStatus settable(Driver d, ID id, pid_t pid, const Address *a, Boolean *out) {
    if (!has(d, id, pid, a)) return kAudioHardwareUnknownPropertyError;
    *out = (id == Mic || id == Feed) && a->mSelector == kAudioStreamPropertyIsActive;
    return noErr;
}
static OSStatus set(Driver d, ID id, pid_t pid, const Address *a, UInt32 n, const void *q,
                    UInt32 size, const void *data) {
    if (!a || !data || !has(d, id, pid, a)) return kAudioHardwareUnknownPropertyError;
    if ((id != Mic && id != Feed) || a->mSelector != kAudioStreamPropertyIsActive)
        return kAudioHardwareUnsupportedOperationError;
    if (size != sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
    UInt32 value;
    memcpy(&value, data, sizeof(value));
    if (atomic_exchange(id == Mic ? &inputEnabled : &outputEnabled, value != 0) != (value != 0) && host)
        host->PropertiesChanged(host, id, 1, a);
    return noErr;
}

static OSStatus start(Driver d, ID id, UInt32 who) {
    if (id != Device) return kAudioHardwareBadDeviceError;
    pthread_mutex_lock(&lifecycle);
    if (atomic_load(&clients) == 0) {
        for (size_t i=0; i<Capacity; ++i) atomic_store_explicit(&ring[i], 0, memory_order_relaxed);
        atomic_store(&origin, mach_absolute_time());
        atomic_fetch_add(&generation, 1);
    }
    atomic_fetch_add(&clients, 1);
    pthread_mutex_unlock(&lifecycle);
    return noErr;
}
static OSStatus stop(Driver d, ID id, UInt32 who) {
    if (id != Device) return kAudioHardwareBadDeviceError;
    pthread_mutex_lock(&lifecycle);
    if (atomic_load(&clients)) atomic_fetch_sub(&clients, 1);
    pthread_mutex_unlock(&lifecycle);
    return noErr;
}
static OSStatus timestamp(Driver d, ID id, UInt32 who, Float64 *frame, UInt64 *time, UInt64 *seed) {
    UInt64 anchor = atomic_load_explicit(&origin, memory_order_acquire);
    UInt64 elapsed = mach_absolute_time() - anchor;
    *frame = floor(elapsed / (ticksPerFrame * Period)) * Period;
    *time = anchor + (UInt64)(*frame * ticksPerFrame);
    *seed = atomic_load_explicit(&generation, memory_order_acquire);
    return noErr;
}
static OSStatus will(Driver d, ID id, UInt32 who, UInt32 op, Boolean *doing, Boolean *inPlace) {
    *doing = op == kAudioServerPlugInIOOperationWriteMix || op == kAudioServerPlugInIOOperationReadInput;
    *inPlace = true;
    return noErr;
}
static OSStatus boundary(Driver d, ID id, UInt32 who, UInt32 op, UInt32 frames, const Cycle *cycle) {
    return noErr;
}
static OSStatus process(Driver d, ID id, ID stream, UInt32 who, UInt32 op, UInt32 frames,
                        const Cycle *cycle, void *buffer, void *other) {
    if (id != Device || !cycle || !buffer) return kAudioHardwareIllegalOperationError;
    Float32 *samples = buffer;
    if (stream == Feed && op == kAudioServerPlugInIOOperationWriteMix) {
        bool enabled = atomic_load_explicit(&outputEnabled, memory_order_relaxed);
        uint64_t frame = (int64_t)cycle->mOutputTime.mSampleTime;
        for (UInt32 i=0; i<frames; ++i, ++frame) {
            float f = enabled && isfinite(samples[i]) ? samples[i] : 0;
            int16_t sample = f >= 1 ? INT16_MAX : f <= -1 ? INT16_MIN : (int16_t)(f * 32768);
            uint64_t data = (frame << 16) | (uint16_t)sample;
            atomic_store_explicit(&ring[frame % Capacity], data, memory_order_release);
        }
    } else if (stream == Mic && op == kAudioServerPlugInIOOperationReadInput) {
        bool enabled = atomic_load_explicit(&inputEnabled, memory_order_relaxed);
        uint64_t frame = (int64_t)cycle->mInputTime.mSampleTime - Delay;
        for (UInt32 i=0; i<frames; ++i, ++frame) {
            uint64_t data = atomic_load_explicit(&ring[frame % Capacity], memory_order_acquire);
            samples[i] = enabled && (data >> 16) == (frame & UINT64_C(0xffffffffffff))
                ? (int16_t)(data & 65535) / 32768.0f : 0;
        }
    }
    return noErr;
}

static AudioServerPlugInDriverInterface interface = {
    .QueryInterface = query, .AddRef = retain, .Release = release, .Initialize = initialize,
    .CreateDevice = create, .DestroyDevice = destroy, .AddDeviceClient = client, .RemoveDeviceClient = client,
    .PerformDeviceConfigurationChange = change, .AbortDeviceConfigurationChange = change,
    .HasProperty = has, .IsPropertySettable = settable, .GetPropertyDataSize = sizeOf,
    .GetPropertyData = get, .SetPropertyData = set, .StartIO = start, .StopIO = stop,
    .GetZeroTimeStamp = timestamp, .WillDoIOOperation = will,
    .BeginIOOperation = boundary, .DoIOOperation = process, .EndIOOperation = boundary
};
