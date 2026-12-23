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
    private var shown: ScreenPose?
    /// Sizes and turns of the newest frame on a phone that folds.
    private var detail: String?
    var note: String? { lock.withLock { detail } }

    /// How iOS described a frame's shape. Only a phone with two screens needs it.
    private struct Shape {
        var marked = 0
        var content = [CGRect]()
    }
    // Only accessed on videoQueue. A trailing render preserves the last
    // visual change in a burst even if the display goes completely idle.
    private var pending: (CVPixelBuffer, TimeInterval, Shape)?
    /// The newest frame, kept on a phone that folds. The fold may be noticed
    /// after it arrived, and a still screen sends no other.
    private var newest: (CVPixelBuffer, Shape)?
    private var scheduled = false
    private var nextRender = 0.0
    private let renderer = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!

    init(pose: ScreenPose?, pcm: @escaping (Data) -> Void, fail: @escaping (String?) -> Void) {
        shown = pose
        sink = pcm
        self.fail = fail
        super.init()
    }
    var pose: ScreenPose? { lock.withLock { shown } }
    /// The phone was folded, opened or turned. Read the newest frame again.
    func follow(_ pose: ScreenPose) {
        lock.withLock { shown = pose }
        videoQueue.async { [self] in
            guard let (pixels, shape) = newest else { return }
            pending = (pixels, now, shape)
            render()
        }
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
                newest = nil
                lock.withLock { current = nil; videoAt = 0 }
                return
            default: break
            }
        }
        guard sample.dataReadiness == .ready, let pixels = sample.imageBuffer else { return }
        let orientation = (info?[.videoOrientation] as? NSNumber)?.uint32Value
        var shape = Shape()
        if pose?.folds == true {
            shape = Self.shape(info, orientation: orientation)
            newest = (pixels, shape)
        } else {
            guard CVPixelBufferGetHeight(pixels) > CVPixelBufferGetWidth(pixels),
                  orientation == nil || orientation == CGImagePropertyOrientation.up.rawValue else {
                finish("Turn your iPhone upright, then start again.")
                return
            }
        }
        let t = now
        pending = (pixels, t, shape)
        guard !scheduled else { return }
        if t >= nextRender {
            render()
        } else {
            scheduled = true
            videoQueue.asyncAfter(deadline: .now() + (nextRender - t)) { [weak self] in self?.render() }
        }
    }

    /// The attached part in use is in points of the frame. Try it with and
    /// without the frame's scale. The screen's own shape decides.
    private static func shape(_ info: [SCStreamFrameInfo: Any]?, orientation: UInt32?) -> Shape {
        var shape = Shape()
        switch orientation.flatMap(CGImagePropertyOrientation.init) {
        case .right: shape.marked = 1
        case .down: shape.marked = 2
        case .left: shape.marked = 3
        default: break
        }
        if let value = info?[.contentRect] {
            let rect = (value as? NSValue)?.cgRectValue ??
                (CFGetTypeID(value as CFTypeRef) == CFDictionaryGetTypeID() ? CGRect(dictionaryRepresentation: value as! CFDictionary) : nil)
            if let rect, rect.width > 0, rect.height > 0 {
                let scale = (info?[.scaleFactor] as? NSNumber)?.doubleValue ?? 1
                shape.content = [rect.applying(CGAffineTransform(scaleX: scale, y: scale)), rect]
            }
        }
        return shape
    }

    /// The lit screen, upright, from whatever part of the frame shows it.
    private func screen(_ image: CIImage, _ shape: Shape, pose: ScreenPose) -> CIImage {
        let size = image.extent.size
        func place(_ part: CGRect) -> CGRect {
            CGRect(x: part.minX, y: size.height - part.maxY, width: part.width, height: part.height)
        }
        let plan = ScreenFit.plan(size, marked: shape.marked, content: shape.content, pose: pose) { part in
            var bytes = [UInt8](repeating: 255, count: 32 * 32 * 4)
            let cut = image.cropped(to: place(part))
            let small = cut.transformed(by: CGAffineTransform(translationX: -cut.extent.minX, y: -cut.extent.minY)
                .concatenating(CGAffineTransform(scaleX: 32 / cut.extent.width, y: 32 / cut.extent.height)))
            renderer.render(small, toBitmap: &bytes, rowBytes: 128, bounds: CGRect(x: 0, y: 0, width: 32, height: 32),
                            format: .RGBA8, colorSpace: space)
            return bytes.enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element < 12 }
        }
        described(ScreenFit.note(size, marked: shape.marked, content: shape.content, plan: plan))
        let turns: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        let part = image.cropped(to: place(plan.crop).integral).oriented(turns[plan.turn & 3])
        let target = pose.size(within: 1536)
        return part.transformed(by: CGAffineTransform(translationX: -part.extent.minX, y: -part.extent.minY)
            .concatenating(CGAffineTransform(scaleX: target.width / part.extent.width, y: target.height / part.extent.height)))
            .cropped(to: CGRect(origin: .zero, size: target))
    }

    private func described(_ text: String) { lock.withLock { detail = text } }

    private func render() {
        scheduled = false
        guard let (pixels, when, shape) = pending, live else { pending = nil; return }
        pending = nil
        nextRender = now + 1.0 / 24
        // A software CIContext works after a switch to another app, where the
        // system may revoke GPU access. The stream normally scales at source.
        let image = CIImage(cvPixelBuffer: pixels)
        let scaled: CIImage
        if let pose, pose.folds {
            scaled = screen(image, shape, pose: pose)
        } else {
            let ratio = min(1, 1536 / image.extent.height)
            scaled = image.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
        }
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

    /// Set for a phone with two screens. Others stay as they are.
    private(set) var pose: ScreenPose?
    init(pose: ScreenPose? = nil, pcm: @escaping (Data) -> Void) {
        self.pose = pose
        self.pcm = pcm
        super.init()
    }
    func follow(_ pose: ScreenPose) {
        self.pose = pose
        media?.follow(pose)
    }
    /// What iOS shares on this phone, for the report. Numbers only.
    private var content: String?
    private var lastFrame: String?
    var note: String? {
        guard let content else { return nil }
        return content + ((media?.note ?? lastFrame).map { " · frame " + $0 } ?? "")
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
            // 在系统共享面板尚未关闭前，用户可能先误点单 App 或先点列表再开麦克风；
            // 仍在 .picker 阶段时原地等待下一次更新，不提前结束后台会话。
            guard filter.style == .display else {
                if stage != .picker { end("Choose Share Entire Screen to control other apps.") }
                return
            }
            guard filter.isMicrophoneEnabled else {
                if stage != .picker { end("Turn on Microphone in the sharing panel and try again.") }
                return
            }
            guard stage == .picker else { return }
            stage = .starting
            await start(filter)
        }
    }

    private func start(_ filter: SCContentFilter) async {
        do {
            let session = AVAudioSession.sharedInstance()
            // Music and videos keep playing, and starting one doesn't end the call.
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            Self.audioOwner = self
            observeInterruptions()
            let config = SCStreamConfiguration()
            config.capturesAudio = false
            let points = filter.contentRect.size
            if pose?.folds == true || points.width >= points.height {
                content = "\(Int(points.width.rounded()))x\(Int(points.height.rounded())) at \(filter.pointPixelScale)x"
            }
            if pose?.folds == true {
                // Which screen this describes isn't certain, and the other one
                // may light up later. Take whole frames and find it in them.
            } else if points.width > 0, points.height > 0 {
                guard points.height > points.width else { end("Turn your iPhone upright and try again."); return }
                let scale = min(max(1, CGFloat(filter.pointPixelScale)), 1536 / points.height)
                config.width = max(2, Int((points.width * scale / 2).rounded()) * 2)
                config.height = max(2, Int((points.height * scale / 2).rounded()) * 2)
            }
            let output = PhoneMedia(pose: pose, pcm: pcm) { [weak self] message in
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
                var microphone = MicWatch()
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
                    // Folding switches one screen off and the other on.
                    let gap: TimeInterval = pose?.folds == true ? 6 : 2
                    if (stage == .starting && now - start > 12) || now - (unavailableSince ?? now) > gap {
                        end("Screen sharing paused. Return to the app and try again.")
                        return
                    }
                    if stage == .live {
                        switch microphone.step(at: now, lastAudio: lastAudioAt) {
                        case .fine: break
                        case .reclaim: Self.reclaim()
                        case .lost:
                            end("Another app kept the microphone, so the call ended. Start again when it’s free.")
                            return
                        }
                    } else if now - max(start, lastAudioAt) > 6 {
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

    /// Off the main thread, because iOS may take a moment to answer.
    private static func reclaim() {
        Task.detached(priority: .userInitiated) { try? AVAudioSession.sharedInstance().setActive(true) }
    }

    private func observeInterruptions() {
        let center = NotificationCenter.default
        notices.append(center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification,
                                           object: nil, queue: .main) { [weak self] _ in
            // The watchdog keeps trying. A phone call can last, so it gives up.
            Task { @MainActor in if self?.stage != .ended { Self.reclaim() } }
        })
        notices.append(center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.end("Your iPhone locked, so the call ended. Start again when you’re ready.") }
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
        lastFrame = media?.note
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
    let pose: ScreenPose? = nil
    let note: String? = nil
    init(pose: ScreenPose? = nil, pcm: @escaping (Data) -> Void) { super.init() }
    func follow(_ pose: ScreenPose) {}
    func watch(_ change: @escaping @Sendable () -> Void) {}
    func present() { onEnd?("Use a physical iPhone to share the screen and microphone.") }
    func stop() async { onReady = nil; onEnd = nil }
}
#endif
