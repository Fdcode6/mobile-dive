import AVFAudio
import CoreGraphics
import Foundation
import UIKit

#if !targetEnvironment(simulator)
import CoreImage
import ImageIO
@preconcurrency import ScreenCaptureKit

/// One session, one pair of serial callback queues. Screens and audio never
/// touch storage. Keep the last frame on a still screen, but invalidate it on
/// interrupted capture so a stopped session can't supply a fresh-looking view.
private final class PhoneMedia: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let videoQueue = DispatchQueue(label: "dive.display", qos: .userInitiated)
    let audioQueue = DispatchQueue(label: "dive.voice", qos: .userInteractive)
    private let audio = CaptureAudio()
    private let fail: (String?) -> Void
    private let lock = NSLock()
    private var sink: ((Data) -> Void)?
    private var current: CGImage?
    private var videoAt = 0.0
    private var audioAt = 0.0
    private var peak: Float = 0
    private var changed: (@Sendable () -> Void)?

    // Only accessed on videoQueue. A trailing render preserves the last
    // visual change in a burst even if the display goes completely idle.
    private var pending: (CVPixelBuffer, TimeInterval)?
    private var scheduled = false
    private var nextRender = 0.0
    private let renderer = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!

    init(pcm: @escaping (Data) -> Void, fail: @escaping (String?) -> Void) {
        sink = pcm
        self.fail = fail
        super.init()
    }

    var latestFrame: CGImage? { lock.withLock { current } }
    var lastFrameAt: Double { lock.withLock { videoAt } }
    var lastAudioAt: Double { lock.withLock { audioAt } }
    var level: Float { lock.withLock { peak } }
    private var live: Bool { lock.withLock { sink != nil } }
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Called on the capture queue after each new frame.
    func watch(_ change: @escaping @Sendable () -> Void) { lock.withLock { changed = change } }

    @discardableResult func invalidate() -> Bool {
        lock.withLock {
            guard sink != nil else { return false }
            sink = nil
            changed = nil
            current = nil
            videoAt = 0
            audioAt = 0
            peak = 0
            return true
        }
    }
    private func finish(_ reason: String?) {
        if invalidate() { fail(reason) }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let failure = error as NSError
        let stopped = failure.domain == SCStreamErrorDomain && failure.code == SCStreamError.userStopped.rawValue
        finish(stopped ? nil : "Screen sharing ended. Start again when you're ready.")
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard live, sample.isValid else { return }
        switch type {
        case .microphone:
            guard sample.dataReadiness == .ready else { return }
            do {
                try audio.process(sample) { data, volume in
                    let destination = lock.withLock { () -> ((Data) -> Void)? in
                        guard let sink else { return nil }
                        audioAt = now
                        peak = max(volume, peak * 0.86)
                        return sink
                    }
                    destination?(data)
                }
            } catch {
                finish("The microphone format changed. Check the input and try again.")
            }
        case .screen:
            receiveFrame(sample)
        default:
            break
        }
    }

    private func receiveFrame(_ sample: CMSampleBuffer) {
        let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]])?.first
        if let value = info?[.status] as? NSNumber, let status = SCFrameStatus(rawValue: value.intValue) {
            switch status {
            case .idle: return
            case .stopped: finish(nil); return
            case .blank, .suspended:
                pending = nil
                lock.withLock { current = nil; videoAt = 0 }
                return
            default: break
            }
        }
        guard sample.dataReadiness == .ready, let pixels = sample.imageBuffer else { return }
        let orientation = (info?[.videoOrientation] as? NSNumber)?.uint32Value
        guard CVPixelBufferGetHeight(pixels) > CVPixelBufferGetWidth(pixels),
              orientation == nil || orientation == CGImagePropertyOrientation.up.rawValue else {
            finish("Turn your iPhone upright, then start again.")
            return
        }
        let t = now
        pending = (pixels, t)
        guard !scheduled else { return }
        if t >= nextRender {
            render()
        } else {
            scheduled = true
            videoQueue.asyncAfter(deadline: .now() + (nextRender - t)) { [weak self] in self?.render() }
        }
    }

    private func render() {
        scheduled = false
        guard let (pixels, when) = pending, live else { pending = nil; return }
        pending = nil
        nextRender = now + 1.0 / 24
        // A software CIContext works after a switch to another app, where the
        // system may revoke GPU access. The stream normally scales at source.
        let image = CIImage(cvPixelBuffer: pixels)
        let ratio = min(1, 1536 / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
        guard let output = renderer.createCGImage(scaled, from: scaled.extent.integral,
                                                   format: .RGBA8, colorSpace: space) else {
            finish("Couldn’t read the screen. Stop sharing and try again.")
            return
        }
        let change = lock.withLock { () -> (@Sendable () -> Void)? in
            guard sink != nil else { return nil }
            current = output
            videoAt = when
            return changed
        }
        change?()
    }
}

/// One instance per deliberate press of Start. Stopping never reopens the
/// picker or switches to the hardware mic outside the system sharing session.
@MainActor final class PhoneCapture: NSObject, SCContentSharingPickerObserver {
    var onReady: (() -> Void)?
    var onEnd: ((String?) -> Void)?
    var latestFrame: CGImage? { media?.latestFrame }
    var lastFrameAt: TimeInterval { media?.lastFrameAt ?? 0 }
    var lastAudioAt: TimeInterval { media?.lastAudioAt ?? 0 }
    var level: Float { media?.level ?? 0 }
    func watch(_ change: @escaping @Sendable () -> Void) { media?.watch(change) }
    var size: CGSize {
        guard let image = latestFrame else { return .zero }
        return CGSize(width: image.width, height: image.height)
    }

    private enum Stage { case idle, permission, picker, starting, live, ended }
    private var stage: Stage = .idle
    private let pcm: (Data) -> Void
    private let picker = SCContentSharingPicker.shared
    private var observing = false
    private var media: PhoneMedia?
    private var capture: SCStream?
    private var notices = [NSObjectProtocol]()
    private var watchdog: Task<Void, Never>?
    private var cleanup: Task<Void, Never>?
    private static weak var audioOwner: PhoneCapture?

    init(pcm: @escaping (Data) -> Void) {
        self.pcm = pcm
        super.init()
    }

    func present() {
        guard stage == .idle else { return }
        stage = .permission
        Task { @MainActor [weak self] in
            let granted = await AVAudioApplication.requestRecordPermission()
            guard let self, stage == .permission else { return }
            guard granted else {
                let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Mobile Dive"
                end("Allow Microphone in Settings → Apps → \(name).")
                return
            }
            guard UIApplication.shared.applicationState != .background else {
                end("Return to the app to start sharing.")
                return
            }
            guard picker.isAvailable else { end("End any other screen sharing session and try again."); return }
            stage = .picker
            picker.add(self)
            observing = true
            var settings = SCContentSharingPickerConfiguration()
            settings.showsMicrophoneControl = true
            picker.defaultConfiguration = settings
            picker.isActive = true
            picker.present(using: .display)
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor [weak self] in
            if self?.stage == .picker { self?.end(nil) }
        }
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor [weak self] in self?.end("Couldn’t open screen sharing. Please try again.") }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter,
                                          for stream: SCStream?) {
        Task { @MainActor [weak self] in
            guard let self, observing, stage != .ended else { return }
            guard filter.style == .display else { end("Choose Share Entire Screen to control other apps."); return }
            guard filter.isMicrophoneEnabled else { end("Turn on Microphone in the sharing panel and try again."); return }
            guard stage == .picker else { return }
            stage = .starting
            await start(filter)
        }
    }

    private func start(_ filter: SCContentFilter) async {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            Self.audioOwner = self
            observeInterruptions()
            let config = SCStreamConfiguration()
            config.capturesAudio = false
            let points = filter.contentRect.size
            if points.width > 0, points.height > 0 {
                guard points.height > points.width else { end("Turn your iPhone upright and try again."); return }
                let scale = min(max(1, CGFloat(filter.pointPixelScale)), 1536 / points.height)
                config.width = max(2, Int((points.width * scale / 2).rounded()) * 2)
                config.height = max(2, Int((points.height * scale / 2).rounded()) * 2)
            }
            let output = PhoneMedia(pcm: pcm) { [weak self] message in
                Task { @MainActor in self?.end(message) }
            }
            let stream = SCStream(filter: filter, configuration: config, delegate: output)
            media = output
            capture = stream
            try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: output.audioQueue)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.videoQueue)
            let start = ProcessInfo.processInfo.systemUptime
            watchdog = Task { @MainActor [weak self] in
                var unavailableSince: TimeInterval?
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard let self, !Task.isCancelled, stage != .ended else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    if stage == .live && !stream.isCapturing { end(nil); return }
                    // During an app switch iOS may suspend the display briefly.
                    // The sink drops its old frame immediately. Allow recovery
                    // without relying on new frames while the display is idle.
                    if stage == .live && latestFrame == nil {
                        if unavailableSince == nil { unavailableSince = now }
                    } else {
                        unavailableSince = nil
                    }
                    if (stage == .starting && now - start > 12) || now - (unavailableSince ?? now) > 2 {
                        end("Screen sharing paused. Return to the app and try again.")
                        return
                    }
                    if now - max(start, lastAudioAt) > 6 {
                        end("No microphone audio. Close other screen viewers and try again.")
                        return
                    }
                }
            }
            try await stream.startCapture()
            guard stage == .starting else { try? await stream.stopCapture(); return }
            while stage == .starting {
                if latestFrame != nil && lastAudioAt > 0 {
                    stage = .live
                    onReady?()
                    return
                }
                try await Task.sleep(for: .milliseconds(40))
            }
        } catch {
            if stage != .ended { end("Couldn’t start sharing. Check your microphone and try again.") }
        }
    }

    private func observeInterruptions() {
        let center = NotificationCenter.default
        notices.append(center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification,
                                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.end("Audio was interrupted. Start again when you’re ready.") }
        })
        notices.append(center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.end(nil) }
        })
    }

    private func end(_ reason: String?) {
        guard stage != .ended else { return }
        let notify = onEnd
        terminate()
        notify?(reason)
    }

    private func terminate() {
        guard stage != .ended else { return }
        stage = .ended
        onEnd = nil
        onReady = nil
        media?.invalidate()
        media = nil
        watchdog?.cancel()
        watchdog = nil
        for notice in notices { NotificationCenter.default.removeObserver(notice) }
        notices.removeAll()
        if observing {
            observing = false
            picker.remove(self)
            picker.isActive = false
        }
        let stream = capture
        capture = nil
        cleanup = Task { @MainActor [self] in
            if let stream { try? await stream.stopCapture() }
            if Self.audioOwner === self {
                Self.audioOwner = nil
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    func stop() async {
        terminate()
        await cleanup?.value
    }
}
#else
@MainActor final class PhoneCapture: NSObject {
    var onReady: (() -> Void)?
    var onEnd: ((String?) -> Void)?
    let latestFrame: CGImage? = nil
    let lastFrameAt: TimeInterval = 0
    let lastAudioAt: TimeInterval = 0
    let level: Float = 0
    let size: CGSize = .zero
    init(pcm: @escaping (Data) -> Void) { super.init() }
    func watch(_ change: @escaping @Sendable () -> Void) {}
    func present() { onEnd?("Use a physical iPhone to share the screen and microphone.") }
    func stop() async { onReady = nil; onEnd = nil }
}
#endif
