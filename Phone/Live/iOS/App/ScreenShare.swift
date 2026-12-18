import Foundation
import AVFAudio

#if !targetEnvironment(simulator)
import ScreenCaptureKit

/// Capture queues never touch the UI. On stop, invalidate the sink before
/// requesting system teardown so late callbacks cannot restart a session.
final class LiveMedia: NSObject, SCStreamOutput, SCStreamDelegate {
    let encoder = ScreenEncoder()
    private let lock = NSLock()
    private var link: LiveLink?
    private var lastAudio = 0.0, lastVideo = 0.0
    private var peak: Float = 0
    private var capturedVideo = 0, capturedAudio = 0
    private let failure: (String) -> Void
    private lazy var converter = VoiceConverter { [weak self] bytes, level in
        guard let self else { return }
        let sink = self.lock.withLock {
            self.lastAudio = ProcessInfo.processInfo.systemUptime
            self.peak = max(self.peak, level)
            self.capturedAudio += 1
            return self.link
        }
        sink?.send(.audio, bytes)
    }

    init(link: LiveLink, failure: @escaping (String) -> Void) {
        self.link = link
        self.failure = failure
        super.init()
        encoder.send = { [weak self] frame, keyframe in
            guard let self else { return }
            let sink = self.lock.withLock {
                self.lastVideo = ProcessInfo.processInfo.systemUptime
                self.capturedVideo += 1
                return self.link
            }
            sink?.send(keyframe ? .keyframe : .video, frame)
        }
        encoder.failed = failure
    }

    func stop() { lock.withLock { link = nil } }

    func sample() -> (video: Double, audio: Double, peak: Float, pictures: Int, packets: Int) {
        lock.withLock {
            defer { peak = 0 }
            return (lastVideo, lastAudio, peak, capturedVideo, capturedAudio)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        failure("Screen sharing ended.")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard buffer.isValid, buffer.dataReadiness == .ready, lock.withLock({ link != nil }) else { return }
        switch type {
        case .screen: encoder.encode(buffer)
        case .microphone:
            do { try converter.convert(buffer) }
            catch { failure("Microphone audio changed. Check the input and try again.") }
        default: break
        }
    }
}

@MainActor final class ScreenShare: NSObject, SCContentSharingPickerObserver {
    weak var owner: Call?
    let picker = SCContentSharingPicker.shared
    private var filter: SCContentFilter?
    private var capture: SCStream?
    private var media: LiveMedia?

    init(owner: Call) {
        self.owner = owner
        super.init()
        picker.add(self)
    }

    func present() {
        var settings = SCContentSharingPickerConfiguration()
        settings.showsMicrophoneControl = true
        picker.defaultConfiguration = settings
        picker.isActive = true
        picker.present()
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in self.owner?.end() }
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in self.owner?.end("Screen sharing is unavailable. End any active screen recording first.") }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter,
                                          for stream: SCStream?) {
        Task { @MainActor in
            guard let owner = self.owner else { return }
            guard filter.isMicrophoneEnabled else {
                owner.end("Turn on Microphone in the screen sharing picker, then start again.")
                return
            }
            guard self.filter == nil else { return }
            self.filter = filter
            owner.connect()
        }
    }

    func start(_ link: LiveLink) async throws {
        guard let filter, let owner else { throw CancellationError() }
        let av = AVAudioSession.sharedInstance()
        try av.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try av.setActive(true)
        let config = SCStreamConfiguration()
        config.capturesAudio = false
        // iOS supplies native-rate callbacks. Rate-limit before VideoToolbox,
        // and let the system scale during capture instead of copying frames.
        let bounds = filter.contentRect.size
        let scale = CGFloat(filter.pointPixelScale)
        if let (w, h) = StreamBudget.size(width: Int(bounds.width * scale),
                                         height: Int(bounds.height * scale)) {
            config.width = w
            config.height = h
        }
        let output = LiveMedia(link: link) { [weak self] reason in
            Task { @MainActor in self?.owner?.end(reason) }
        }
        let stream = SCStream(filter: filter, configuration: config, delegate: output)
        media = output
        capture = stream
        try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: DispatchQueue(label: "live.mic", qos: .userInteractive))
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "live.video", qos: .userInitiated))
        try await stream.startCapture()
        guard self.owner === owner else {
            try? await stream.stopCapture()
            throw CancellationError()
        }
    }

    func requestKeyframe() { media?.encoder.needKeyframe() }
    func poll() {
        guard let values = media?.sample() else { return }
        owner?.received(video: values.video, audio: values.audio, peak: values.peak,
                        frames: values.pictures, packets: values.packets)
    }
    func stop() async {
        owner = nil
        media?.stop()
        picker.remove(self)
        picker.isActive = false
        if let capture {
            try? await capture.stopCapture()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        capture = nil
        media = nil
        filter = nil
    }
}
#else
@MainActor final class ScreenShare {
    weak var owner: Call?
    init(owner: Call) { self.owner = owner }
    func present() { owner?.end("Screen sharing requires a physical iPhone running iOS 27.") }
    func start(_ link: LiveLink) async throws { throw CancellationError() }
    func requestKeyframe() {}
    func poll() {}
    func stop() async {}
}
#endif
