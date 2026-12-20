import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import AppKit

// macOS 26+. The owner serializes start/write/stop and status reads. Core Audio
// consumes the ring on its own queue. Only the input default ever changes.
final class AudioBridge {
    struct Issue: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static let deviceUIDs = ["SkydiveLiveMicrophone_UID", "SkywireMicrophone_UID"]
    private static let hal = AudioObjectID(kAudioObjectSystemObject)
    private static let mic = kAudioHardwarePropertyDefaultInputDevice
    private static let input = kAudioObjectPropertyScopeInput

    private static func uint(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32 {
        var a = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: 0)
        var n: UInt32 = 4, value: UInt32 = 0
        return AudioObjectGetPropertyData(object, &a, 0, nil, &n, &value) == noErr ? value : 0
    }

    private static func list(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: 0)
        var n: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &n) == noErr, n > 0, n % 4 == 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(n / 4))
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &n, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(n / 4)))
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        guard object != kAudioObjectUnknown else { return nil }
        var a = AudioObjectPropertyAddress(mSelector: selector,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var value: Unmanaged<CFString>?
        var n = UInt32(MemoryLayout<CFString>.size)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &n, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func uid(_ object: AudioObjectID) -> String? {
        string(object, kAudioDevicePropertyDeviceUID)
    }

    private static func id(_ uid: String) -> AudioObjectID? {
        list(hal, kAudioHardwarePropertyDevices).first { self.uid($0) == uid }
    }

    private static func pick() -> (AudioObjectID, String)? {
        for name in deviceUIDs {
            if let device = id(name),
               uint(device, kAudioDevicePropertyDeviceCanBeDefaultDevice, input) == 1,
               uint(device, kAudioDevicePropertyDeviceIsAlive) == 1,
               !list(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).isEmpty {
                return (device, name)
            }
        }
        return nil
    }

    @discardableResult private static func select(_ id: AudioObjectID) -> Bool {
        var a = AudioObjectPropertyAddress(mSelector: mic, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var target = id
        guard AudioObjectSetPropertyData(hal, &a, 0, nil, 4, &target) == noErr else { return false }
        for _ in 0..<50 {
            if uint(hal, mic) == id { return true }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return uint(hal, mic) == id
    }

    private struct InputReader {
        let pid: UInt32
        let bundleID: String?
    }

    private static func readers(of id: AudioObjectID) -> [InputReader] {
        guard id != 0 else { return [] }
        return list(hal, kAudioHardwarePropertyProcessObjectList).compactMap { process in
            guard uint(process, kAudioProcessPropertyIsRunningInput) == 1,
                  list(process, kAudioProcessPropertyDevices, input).contains(id) else { return nil }
            let bundle = string(process, kAudioProcessPropertyBundleID)
            return InputReader(pid: uint(process, kAudioProcessPropertyPID),
                               bundleID: bundle?.isEmpty == false ? bundle : nil)
        }
    }

    static func executablePath(of pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    static func isAllowedVoiceReader(pid: UInt32, skydivePID: pid_t,
                                     bundleID: String?, executablePath: String?) -> Bool {
        if skydivePID > 0 && pid == UInt32(skydivePID) { return true }
        guard pid <= UInt32(Int32.max),
              executablePath == "/usr/libexec/replayd" else { return false }
        let resolvedBundle = bundleID ?? NSRunningApplication(processIdentifier: pid_t(pid))?.bundleIdentifier
        return resolvedBundle == "com.apple.replayd"
    }

    // Preflight touches device metadata only. This does not request microphone access.
    static var available: Bool { pick() != nil }
    static var availableUID: String? { pick()?.1 }

    private var previousUID: String?
    private var selected: AudioObjectID = 0
    private var selectedUID: String?
    private var queue: AudioQueueRef?
    private let samples = MicrophoneSamples()

    init() {}
    deinit { stop() }

    var anyInputClient: Bool { !Self.readers(of: selected).isEmpty }
    // ScreenCaptureKit opens the device via Apple's replayd on macOS 27.
    // Only accept that system helper or the verified Skydive process.
    // replayd is a LaunchAgent, so NSRunningApplication(processIdentifier:)
    // can return nil; use Core Audio's process bundle ID and proc_pidpath instead.
    func hasVoiceReader(_ pid: pid_t) -> Bool {
        let readers = Self.readers(of: selected)
        return !readers.isEmpty && readers.allSatisfy { reader in
            if pid > 0 && reader.pid == UInt32(pid) { return true }
            let path = reader.pid <= UInt32(Int32.max) ? Self.executablePath(of: pid_t(reader.pid)) : nil
            return Self.isAllowedVoiceReader(pid: reader.pid, skydivePID: pid,
                                             bundleID: reader.bundleID, executablePath: path)
        }
    }
    func isUsingInput(pid: pid_t) -> Bool {
        pid > 0 && Self.readers(of: selected).contains { $0.pid == UInt32(pid) }
    }

    var routeValid: Bool {
        guard let queue, selected != 0, let selectedUID,
              Self.uint(Self.hal, Self.mic) == selected,
              Self.uint(selected, kAudioDevicePropertyDeviceIsAlive) == 1,
              Self.uid(selected) == selectedUID, Self.destination(queue) == selectedUID else { return false }
        var running: UInt32 = 0, size: UInt32 = 4
        return AudioQueueGetProperty(queue, kAudioQueueProperty_IsRunning, &running, &size) == noErr
            && running == 1 && samples.healthy
    }

    private static func destination(_ queue: AudioQueueRef) -> String? {
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<CFString>.size)
        guard AudioQueueGetProperty(queue, kAudioQueueProperty_CurrentDevice, &value, &size) == noErr
            else { return nil }
        return value?.takeRetainedValue() as String?
    }

    func start() throws {
        guard queue == nil else { throw Issue("The voice bridge is already active.") }
        guard let (device, name) = Self.pick() else {
            throw Issue("Install Skydive Microphone on the Mac, then reconnect.")
        }
        guard let oldName = Self.uid(Self.uint(Self.hal, Self.mic)) else {
            throw Issue("Choose a working Mac microphone and reconnect.")
        }
        guard Self.uint(device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 0 else {
            throw Issue("The virtual microphone is busy. End the other session and reconnect.")
        }

        var pcm = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
            mBitsPerChannel: 16, mReserved: 0)
        var ref: AudioQueueRef?
        let context = Unmanaged.passUnretained(samples).toOpaque()
        let status = AudioQueueNewOutput(&pcm, { ctx, q, b in
            guard let ctx else { return }
            Unmanaged<MicrophoneSamples>.fromOpaque(ctx).takeUnretainedValue().refill(q, b)
        }, context, nil, nil, 0, &ref)
        guard status == noErr, let ref else { throw Issue("Couldn’t prepare microphone audio (\(status)).") }
        queue = ref
        var ready = false
        defer { if !ready { stop() } }
        var target = name as CFString
        let result = withUnsafePointer(to: &target) {
            AudioQueueSetProperty(ref, kAudioQueueProperty_CurrentDevice, $0, UInt32(MemoryLayout<CFString>.size))
        }
        guard result == noErr, Self.destination(ref) == name else {
            throw Issue("Couldn’t bind the virtual microphone (\(result)).")
        }
        samples.reset()
        for _ in 0..<4 {
            var buffer: AudioQueueBufferRef?
            guard AudioQueueAllocateBuffer(ref, UInt32(MicrophoneSamples.tick), &buffer) == noErr,
                  let buffer else { throw Issue("Couldn’t prepare the voice buffer.") }
            samples.refill(ref, buffer)
        }
        guard samples.healthy, AudioQueueStart(ref, nil) == noErr else {
            throw Issue("The virtual microphone wouldn’t start.")
        }
        guard Self.uid(Self.uint(Self.hal, Self.mic)) == oldName else {
            throw Issue("The Mac microphone changed during setup. Please reconnect.")
        }
        selected = device
        selectedUID = name
        previousUID = oldName
        guard Self.select(device) else { throw Issue("Couldn’t select the Skydive microphone.") }
        for _ in 0..<50 {
            if routeValid { ready = true; return }
            Thread.sleep(forTimeInterval: 0.01)
        }
        throw Issue("The microphone route changed. Please reconnect.")
    }

    func write(_ pcm: Data) {
        guard queue != nil else { return }
        samples.append(pcm)
    }

    // The owner must stop Skydive's listening session first to avoid switching
    // an active recording from the phone back to the ambient microphone.
    func stop() {
        if let queue {
            AudioQueueStop(queue, true)
            AudioQueueDispose(queue, true)
            self.queue = nil
        }
        samples.reset()
        if let previousUID, previousUID != selectedUID, let old = Self.id(previousUID),
           Self.uint(old, kAudioDevicePropertyDeviceIsAlive) == 1,
           Self.uint(Self.hal, Self.mic) == selected, Self.uid(selected) == selectedUID {
            Self.select(old)
        }
        previousUID = nil
        selectedUID = nil
        selected = 0
    }
}

// A 160 ms bounded jitter buffer. Drop the oldest bytes on overflow. The
// consumer never waits for data, emits silence when empty and primes before
// resuming. All byte counts represent complete 16-bit samples.
final class MicrophoneSamples {
    static let tick = 960
    private let lock = NSLock()
    private var bytes = [UInt8](repeating: 0, count: 16 * tick)
    private var head = 0, count = 0
    private var primed = false, failed = false
    var healthy: Bool { lock.withLock { !failed } }

    func reset() {
        lock.withLock {
            head = 0; count = 0; primed = false; failed = false
            _ = bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
        }
    }

    func append(_ pcm: Data) {
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 2) else { return }
        let capacity = bytes.count, n = min(pcm.count, capacity)
        pcm.withUnsafeBytes { data in
            let source = data.baseAddress!.advanced(by: data.count - n)
            lock.withLock {
                let tail = (head + count) % capacity, first = min(n, capacity - tail)
                bytes.withUnsafeMutableBytes { buf in
                    let dest = buf.baseAddress!
                    memcpy(dest + tail, source, first)
                    if first < n { memcpy(dest, source + first, n - first) }
                }
                let excess = max(0, count + n - capacity)
                head = (head + excess) % capacity
                count = min(capacity, count + n)
            }
        }
    }

    func read(_ dest: UnsafeMutableRawPointer) {
        let size = Self.tick
        memset(dest, 0, size)
        guard lock.try() else { return }
        defer { lock.unlock() }
        guard primed || count >= 3 * size else { return }
        let n = min(count, size), capacity = bytes.count, first = min(n, capacity - head)
        primed = n == size
        bytes.withUnsafeBytes { data in
            let source = data.baseAddress!
            memcpy(dest, source + head, first)
            if first < n { memcpy(dest + first, source, n - first) }
        }
        count -= n
        head = (head + n) % capacity
    }

    func refill(_ q: AudioQueueRef, _ buffer: AudioQueueBufferRef) {
        read(buffer.pointee.mAudioData)
        buffer.pointee.mAudioDataByteSize = UInt32(Self.tick)
        if AudioQueueEnqueueBuffer(q, buffer, 0, nil) != noErr {
            lock.withLock { failed = true }
        }
    }
}
