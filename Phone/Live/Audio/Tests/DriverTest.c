#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>

typedef AudioServerPlugInDriverRef Driver;
static Driver driver;
static AudioServerPlugInHostInterface host;

#define CALL(method, ...) (*driver)->method(driver, __VA_ARGS__)
#define OK(method, ...) assert(CALL(method, __VA_ARGS__) == noErr)

static void get(AudioObjectID id, AudioObjectPropertySelector key, AudioObjectPropertyScope scope,
                void *dst, UInt32 expected) {
    AudioObjectPropertyAddress a = {key,scope,0};
    assert(CALL(HasProperty,id,0,&a));
    UInt32 n = 0;
    OK(GetPropertyDataSize,id,0,&a,0,NULL,&n);
    assert(n == expected);
    UInt32 used = 0;
    OK(GetPropertyData,id,0,&a,0,NULL,n,&used,dst);
    assert(n == used);
}

int main(int argc,char **argv) {
    assert(argc == 2);
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL,(UInt8 *)argv[1],strlen(argv[1]),true);
    assert(url);
    CFPlugInRef plugin = CFPlugInCreate(NULL,url);
    CFRelease(url);
    assert(plugin);
    CFArrayRef factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID,plugin);
    assert(factories && CFArrayGetCount(factories) == 1);
    IUnknownVTbl **unknown = CFPlugInInstanceCreate(NULL,CFArrayGetValueAtIndex(factories,0),kAudioServerPlugInTypeUUID);
    assert(unknown);
    assert((*unknown)->QueryInterface(unknown, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID),
                                      (void **)&driver) == S_OK);
    (*unknown)->Release(unknown);
    assert(driver);
    OK(Initialize,&host);
    UInt32 global = kAudioObjectPropertyScopeGlobal, input = kAudioObjectPropertyScopeInput;
    UInt32 output = kAudioObjectPropertyScopeOutput;
    UInt32 device = 0, streams[2] = {0}, eligible = 2;
    get(kAudioObjectPlugInObject,kAudioPlugInPropertyDeviceList,global,&device,sizeof(device));
    get(device,kAudioDevicePropertyStreams,global,streams,sizeof(streams));
    assert(streams[0] != streams[1]);
    get(device,kAudioDevicePropertyDeviceCanBeDefaultDevice,input,&eligible,sizeof(eligible));
    assert(eligible == 1);
    get(device,kAudioDevicePropertyDeviceCanBeDefaultDevice,output,&eligible,sizeof(eligible));
    assert(eligible == 0);
    CFStringRef uid;
    get(device,kAudioDevicePropertyDeviceUID,global,&uid,sizeof(uid));
    assert(CFEqual(uid,CFSTR("SkydiveLiveMicrophone_UID")));
    CFRelease(uid);
    for (int i=0;i<2;++i) {
        AudioStreamBasicDescription format = {0};
        get(streams[i],kAudioStreamPropertyVirtualFormat,global,&format,sizeof(format));
        assert(format.mSampleRate == 48000 && format.mBytesPerFrame == 4 && format.mChannelsPerFrame == 1);
    }
    UInt32 delay;
    get(device,kAudioDevicePropertyLatency,input,&delay,sizeof(delay));
    OK(StartIO,device,10);
    UInt64 seed,clock;
    Float64 frame;
    OK(GetZeroTimeStamp,device,10,&frame,&clock,&seed);
    assert(seed && clock && frame >= 0);
    AudioServerPlugInIOCycleInfo cycle = {0};
    enum { N = 2048 };
    float source[N],received[N];
    for (int i=0;i<N;++i) source[i]=((i%255)-127)/128.f;
    const UInt32 read = kAudioServerPlugInIOOperationReadInput, write = kAudioServerPlugInIOOperationWriteMix;
    cycle.mOutputTime.mSampleTime = 32760;
    cycle.mInputTime.mSampleTime = 32760+delay;
    OK(DoIOOperation,device,streams[1],10,write,N,&cycle,source,NULL);
    OK(DoIOOperation,device,streams[0],10,read,N,&cycle,received,NULL);
    assert(!memcmp(source,received,sizeof(source)));
    cycle.mInputTime.mSampleTime += 32768;
    OK(DoIOOperation,device,streams[0],10,read,N,&cycle,received,NULL);
    for (int i=0;i<N;++i) assert(received[i]==0);
    OK(StopIO,device,10);
    OK(StartIO,device,11);
    cycle.mInputTime.mSampleTime -= 32768;
    OK(DoIOOperation,device,streams[0],11,read,N,&cycle,received,NULL);
    for (int i=0;i<N;++i) assert(received[i]==0);
    OK(StopIO,device,11);
    (*driver)->Release(driver);
    CFRelease(factories);
    CFRelease(plugin);
    puts("HAL bundle loaded and passed synthetic loopback tests");
    return 0;
}
