import AVFAudio
import CoreGraphics
import Foundation
import UIKit

/// Keep system messages, userInfo and media out of diagnostics.
enum CaptureStep: String {
    case category = "audio-category", activate = "audio-activate"
    case microphone = "capture-mic", screen = "capture-screen", stream = "capture-start"

    func message(_ code: Int) -> String {
        let text: String
        switch self {
        case .category: text = "iOS couldn’t configure call audio."
        case .activate: text = "iOS couldn’t activate call audio."
        case .microphone: text = "iOS couldn’t attach the shared microphone."
        case .screen: text = "iOS couldn’t attach the shared display."
        case .stream: text = "iOS couldn’t start the sharing stream."
        }
        return "\(text) (\(code)) Try again."
    }
}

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
    private let fail: (String?, String?) -> Void
    private let lock = NSLock()
    private let renderLock = NSLock()
    private var sink: ((Data) -> Void)?
    private var current: CGImage?
    private var videoAt = 0.0
    private var audioAt = 0.0
    private var peak: Float = 0
    private var changed: (@Sendable () -> Void)?
    private var firstTracks: AsyncStream<Void>.Continuation?
    private var shown: ScreenPose?
    private var awaitingPose: Bool
    /// Sizes and turns of the newest frame on a phone that folds.
    private var detail: String?
    var note: String? { lock.withLock { detail } }

    /// How iOS described a frame's shape. Only a phone with two screens needs it.
    private struct Shape {
        var marked = 0
        var content = [CGRect]()
    }
    private struct Geometry: Equatable {
        var width = 0
        var height = 0
        var marked = 0
        var primaryRect = CGRect.zero
    }
    private var rawFrame: (pixels: CVPixelBuffer, shape: Shape, serial: UInt64)?
    private var frameSerial: UInt64 = 0
    private var renderedSerial: UInt64 = 0
    private var lastGeometry = Geometry()
    private var currentGeometrySerial: UInt64 = 0
    private let renderer = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!

    init(pose: ScreenPose?, awaitsPose: Bool = false, pcm: @escaping (Data) -> Void, fail: @escaping (String?, String?) -> Void) {
        shown = pose
        awaitingPose = awaitsPose
        sink = pcm
        self.fail = fail
        super.init()
    }
    var pose: ScreenPose? { lock.withLock { shown } }
    /// The phone was folded, opened or turned. Read the newest frame again.
    func follow(_ pose: ScreenPose) {
        let shouldRender = lock.withLock { () -> Bool in
            shown = pose
            awaitingPose = false
            guard var raw = rawFrame else { return false }
            frameSerial &+= 1
            raw.serial = frameSerial
            rawFrame = raw
            renderedSerial = 0
            return true
        }
        guard shouldRender else { return }
        videoQueue.async { [self] in
            _ = materializeLatest(notifyChange: true)
        }
    }

    /// 后台启动连上控制通道并读回真实 `ScreenPose` 后同步裁正首帧（折叠屏按亮起屏幕裁切旋转，单屏直板机补做竖屏校验）。
    func applyResolvedPose(_ pose: ScreenPose) async {
        lock.withLock {
            shown = pose
            awaitingPose = false
            if pose.folds, var raw = rawFrame {
                frameSerial &+= 1
                raw.serial = frameSerial
                rawFrame = raw
                renderedSerial = 0
            }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            videoQueue.async { [self] in
                defer { done.resume() }
                guard live else { return }
                if pose.folds {
                    _ = materializeLatest(notifyChange: true)
                } else if let raw = lock.withLock({ rawFrame }) {
                    guard CVPixelBufferGetHeight(raw.pixels) > CVPixelBufferGetWidth(raw.pixels),
                          raw.shape.marked == 0 else {
                        finish("请将 iPhone 竖直握持后再试。")
                        return
                    }
                }
            }
        }
    }

    var hasFrame: Bool { lock.withLock { sink != nil && (current != nil || rawFrame != nil) } }
    var geometrySerial: UInt64 { lock.withLock { currentGeometrySerial } }
    var latestFrame: CGImage? {
        if let cached = lock.withLock({ () -> CGImage? in
            guard sink != nil else { return nil }
            if renderedSerial > 0, renderedSerial == frameSerial, let current { return current }
            return nil
        }) {
            return cached
        }
        return materializeLatest(notifyChange: false)
    }
    var lastFrameAt: Double { lock.withLock { videoAt } }
    var lastAudioAt: Double { lock.withLock { audioAt } }
    var level: Float { lock.withLock { peak } }
    private var live: Bool { lock.withLock { sink != nil } }
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Called on the capture queue after each new frame.
    func watch(_ change: @escaping @Sendable () -> Void) { lock.withLock { changed = change } }

    /// Either track can arrive before startCapture returns. Subscribe and
    /// test under the same lock, including when a frame was just invalidated.
    func waitForTracks() async throws -> Bool {
        let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer {
            lock.withLock { firstTracks = nil }
            signal.finish()
        }
        let started = lock.withLock {
            guard sink != nil else { return false }
            firstTracks = signal
            if current != nil && audioAt > 0 { signal.yield(()) }
            return true
        }
        guard started else { return false }
        for await _ in events {
            try Task.checkCancellation()
            if lock.withLock({ current != nil && audioAt > 0 }) { return true }
        }
        try Task.checkCancellation()
        // On stream failure, let the callback end capture with its diagnostic.
        return false
    }

    @discardableResult func invalidate() -> Bool {
        lock.withLock {
            guard sink != nil else { return false }
            sink = nil
            changed = nil
            firstTracks?.finish()
            firstTracks = nil
            rawFrame = nil
            current = nil
            renderedSerial = 0
            videoAt = 0
            audioAt = 0
            peak = 0
            return true
        }
    }
    private func finish(_ reason: String?, diagnostic: String? = nil) {
        if invalidate() { fail(reason, diagnostic) }
    }
    // The owner's report may be shared. Keep only a fixed category and code.
    private static func streamDiagnostic(_ error: NSError, domain: String, userStopped: Int) -> String? {
        let screen = error.domain == domain
        if screen && error.code == userStopped { return nil }
        return (screen ? "SCStream " : "other stream error ") + String(error.code)
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let diagnostic = Self.streamDiagnostic(error as NSError, domain: SCStreamErrorDomain,
                                               userStopped: SCStreamError.userStopped.rawValue)
        finish(diagnostic == nil ? nil : "Screen sharing ended. Start again when you're ready.",
               diagnostic: diagnostic)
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
                        if current != nil { firstTracks?.yield(()) }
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
                lock.withLock {
                    rawFrame = nil
                    current = nil
                    renderedSerial = 0
                    videoAt = 0
                }
                return
            default: break
            }
        }
        guard sample.dataReadiness == .ready, let pixels = sample.imageBuffer else { return }
        let orientation = (info?[.videoOrientation] as? NSNumber)?.uint32Value
        let (folding, waiting) = lock.withLock { (shown?.folds == true, awaitingPose) }
        var shape = Shape()
        if folding || waiting {
            shape = Self.shape(info, orientation: orientation)
        } else {
            guard CVPixelBufferGetHeight(pixels) > CVPixelBufferGetWidth(pixels),
                  orientation == nil || orientation == CGImagePropertyOrientation.up.rawValue else {
                finish("请将 iPhone 竖直握持后再试。")
                return
            }
        }
        let geom = Geometry(
            width: CVPixelBufferGetWidth(pixels),
            height: CVPixelBufferGetHeight(pixels),
            marked: shape.marked,
            primaryRect: shape.content.first ?? .zero
        )
        let t = now
        let (needsInitialRender, notify) = lock.withLock { () -> (Bool, (@Sendable () -> Void)?) in
            guard sink != nil else { return (false, nil) }
            frameSerial &+= 1
            rawFrame = (pixels: pixels, shape: shape, serial: frameSerial)
            videoAt = t
            if geom != lastGeometry {
                lastGeometry = geom
                currentGeometrySerial &+= 1
            }
            let initial = (renderedSerial == 0)
            return (initial, initial ? nil : changed)
        }
        if needsInitialRender {
            _ = materializeLatest(notifyChange: true)
        } else {
            notify?()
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

    /// 生成指定长边上限的正向画面 `CIImage`（不提前栅格化全屏像素，可供按需提取 2K 原生局部高清特写）。
    private func uprightCIImage(pixels: CVPixelBuffer, shape: Shape, pose: ScreenPose?, maxSideCap: CGFloat) -> CIImage {
        let image = CIImage(cvPixelBuffer: pixels)
        if let pose, pose.folds {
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
            let turns: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
            let part = image.cropped(to: place(plan.crop).integral).oriented(turns[plan.turn & 3])
            let target = pose.size(within: maxSideCap)
            return part.transformed(by: CGAffineTransform(translationX: -part.extent.minX, y: -part.extent.minY)
                .concatenating(CGAffineTransform(scaleX: target.width / part.extent.width, y: target.height / part.extent.height)))
                .cropped(to: CGRect(origin: .zero, size: target))
        }
        let maxSide = max(image.extent.width, image.extent.height)
        let ratio = maxSide > 0 ? min(1, maxSideCap / maxSide) : 1
        return image.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
    }

    /// 从当前内存原始高清帧（最高 2670px）中仅栅格化归一化区域 `normalizedRect`（左上角原点 0...1），
    /// 供主动 `zoom_in` 与被动点偏显微镜提取 1:1 清晰局部特写，无需解码整张 2K 全屏图。
    func highResRegion(normalizedRect r: CGRect) -> CGImage? {
        renderLock.withLock {
            let snapshot = lock.withLock { () -> (CVPixelBuffer, Shape, ScreenPose?)? in
                guard sink != nil, let raw = rawFrame else { return nil }
                return (raw.pixels, raw.shape, shown)
            }
            guard let (pixels, shape, pose) = snapshot else { return nil }
            let upright = uprightCIImage(pixels: pixels, shape: shape, pose: pose, maxSideCap: 2670)
            let ext = upright.extent.integral
            guard ext.width >= 16, ext.height >= 16 else { return nil }
            let clampedX = min(max(r.minX, 0), 1)
            let clampedMaxX = min(max(r.maxX, clampedX + 0.02), 1)
            let clampedY = min(max(r.minY, 0), 1)
            let clampedMaxY = min(max(r.maxY, clampedY + 0.02), 1)
            let px = ext.minX + clampedX * ext.width
            let pw = max(16, (clampedMaxX - clampedX) * ext.width)
            let ph = max(16, (clampedMaxY - clampedY) * ext.height)
            // CIImage 坐标系原点在左下角，需将屏幕左上角纵轴翻转。
            let py = ext.minY + (1.0 - clampedMaxY) * ext.height
            let subRect = CGRect(x: px, y: py, width: pw, height: ph).integral.intersection(ext)
            guard subRect.width >= 8, subRect.height >= 8 else { return nil }
            return renderer.createCGImage(upright, from: subRect, format: .RGBA8, colorSpace: space)
        }
    }

    /// 按需惰性软渲染：仅在首帧握手、折叠屏姿态切换或 AI 实际读取 `latestFrame` 抓图时执行一次 CPU `CIContext` 转换，
    /// 避免待命或用户手动滑屏期间每秒 24 次空转软解全屏画面。
    private func materializeLatest(notifyChange: Bool) -> CGImage? {
        renderLock.withLock {
            let snapshot = lock.withLock { () -> (CVPixelBuffer, Shape, UInt64, ScreenPose?)? in
                guard sink != nil else { return nil }
                if renderedSerial > 0, renderedSerial == frameSerial, current != nil { return nil }
                guard let raw = rawFrame else { return nil }
                return (raw.pixels, raw.shape, raw.serial, shown)
            }
            guard let (pixels, shape, serial, pose) = snapshot else {
                return lock.withLock { sink != nil ? current : nil }
            }
            // A software CIContext works after a switch to another app, where the
            // system may revoke GPU access. The stream normally scales at source.
            let image = CIImage(cvPixelBuffer: pixels)
            let scaled: CIImage
            if let pose, pose.folds {
                scaled = screen(image, shape, pose: pose)
            } else {
                let maxSide = max(image.extent.width, image.extent.height)
                let ratio = maxSide > 0 ? min(1, 1536 / maxSide) : 1
                scaled = image.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
            }
            guard let output = renderer.createCGImage(scaled, from: scaled.extent.integral,
                                                       format: .RGBA8, colorSpace: space) else {
                finish("Couldn’t read the screen. Stop sharing and try again.")
                return nil
            }
            let change = lock.withLock { () -> (@Sendable () -> Void)? in
                guard sink != nil else { return nil }
                if serial >= renderedSerial {
                    current = output
                    renderedSerial = serial
                }
                if audioAt > 0 { firstTracks?.yield(()) }
                return notifyChange ? changed : nil
            }
            change?()
            return lock.withLock { sink != nil ? current : nil }
        }
    }
}

/// One instance per deliberate press of Start. Stopping never reopens the
/// picker or switches to the hardware mic outside the system sharing session.
@MainActor final class PhoneCapture: NSObject, SCContentSharingPickerObserver {
    var onApproval: (() throws -> Void)?
    private(set) var failure: (CaptureStep, Int)?
    private(set) var systemSpeech = false
    private var approved: SCContentFilter?
    private let selection = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    var onPicker: (() -> Void)?
    var onReady: (() -> Void)?
    var onEnd: ((String?) -> Void)?
    var hasFrame: Bool { media?.hasFrame ?? false }
    var geometrySerial: UInt64 { media?.geometrySerial ?? 0 }
    var latestFrame: CGImage? { media?.latestFrame }
    func highResRegion(normalizedRect: CGRect) -> CGImage? { media?.highResRegion(normalizedRect: normalizedRect) }
    var lastFrameAt: TimeInterval { media?.lastFrameAt ?? 0 }
    var lastAudioAt: TimeInterval { media?.lastAudioAt ?? 0 }
    var level: Float { media?.level ?? 0 }
    func watch(_ change: @escaping @Sendable () -> Void) { media?.watch(change) }
    var size: CGSize {
        guard let image = latestFrame else { return .zero }
        return CGSize(width: image.width, height: image.height)
    }

    private enum Stage { case idle, permission, picker, approved, starting, live, ended }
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
    /// 后台控制中心/快捷指令首次启动且尚未缓存本机屏幕拓扑时，等待控制通道连上后再判定折叠/竖屏。
    private(set) var awaitsPose: Bool
    init(pose: ScreenPose? = nil, awaitsPose: Bool = false, pcm: @escaping (Data) -> Void) {
        self.pose = pose
        self.awaitsPose = awaitsPose
        self.pcm = pcm
        super.init()
    }
    func follow(_ pose: ScreenPose) {
        self.pose = pose
        self.awaitsPose = false
        media?.follow(pose)
    }
    func applyResolvedPose(_ pose: ScreenPose) async {
        self.pose = pose.folds ? pose : nil
        self.awaitsPose = false
        await media?.applyResolvedPose(pose)
    }
    /// What iOS shares on this phone, for the report. Numbers only.
    private var content: String?
    private var lastFrame: String?
    private var streamError: String?
    var note: String? {
        guard let content else { return streamError }
        let picture = content + ((media?.note ?? lastFrame).map { " · frame " + $0 } ?? "")
        return picture + (streamError.map { " · " + $0 } ?? "")
    }

    /// A control press can activate output before the system picker takes
    /// focus. This category cannot record. Only the approved SCStream below
    /// may provide microphone samples.
    func prepareControlPlayback(_ startPlayer: () -> Bool) -> Bool {
        let app = UIApplication.shared
        guard stage == .idle, onApproval != nil, Self.audioOwner == nil,
              !Task.isCancelled, app.applicationState == .background,
              app.isProtectedDataAvailable else { return false }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch { return false }
        guard startPlayer() else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return false
        }
        Self.audioOwner = self
        return true
    }

    func present() {
        guard stage == .idle else { return }
        stage = .permission
        let fromControl = onApproval != nil
        Task { @MainActor [weak self] in
            let granted: Bool
            if fromControl {
                // Never prompt for first-use microphone access from the background.
                granted = AVAudioApplication.shared.recordPermission == .granted
            } else {
                granted = await AVAudioApplication.requestRecordPermission()
            }
            guard let self, stage == .permission else { return }
            guard granted else {
                let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Mobile Dive"
                end("Allow Microphone in Settings → Apps → \(name).")
                return
            }
            let app = UIApplication.shared
            guard app.isProtectedDataAvailable,
                  (app.applicationState == .background) == fromControl else {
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
            onPicker?()
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor [weak self] in
            if self?.stage == .picker || self?.stage == .approved { self?.end(nil) }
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
                if stage != .picker { end("请选择「共享整个屏幕」以操控其他应用。") }
                return
            }
            guard filter.isMicrophoneEnabled else {
                if stage != .picker { end("请在共享面板中打开麦克风后重试。") }
                return
            }
            guard stage == .picker else { return }
            guard UIApplication.shared.isProtectedDataAvailable else { end(nil); return }
            if onApproval != nil {
                // Hand the selection back to the task performing the intent.
                approved = filter
                stage = .approved
                selection.continuation.yield(())
                return
            }
            stage = .starting
            await start(filter)
        }
    }

    func startApprovedCapture() async {
        for await _ in selection.stream { break }
        guard stage == .approved, let filter = approved, let onApproval else { return }
        approved = nil
        let app = UIApplication.shared
        guard !Task.isCancelled, app.applicationState == .background, app.isProtectedDataAvailable,
              filter.style == .display, filter.isMicrophoneEnabled else { end(nil); return }
        do { try onApproval() }
        catch {
            end("请在系统设置中为「小白助手」开启实时活动，才能从控制中心直接发起操控。")
            return
        }
        stage = .starting
        await start(filter)
    }

    private func configureAudio(_ step: inout CaptureStep) throws {
        guard Self.audioOwner !== self else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
        step = .activate
        do {
            try session.setActive(true)
            Self.audioOwner = self
        } catch let error as NSError where onApproval != nil &&
                error.domain == NSOSStatusErrorDomain &&
                error.code == Int(AVAudioSession.ErrorCode.cannotStartPlaying.rawValue) {
            systemSpeech = true
        }
    }

    private func start(_ filter: SCContentFilter) async {
        var step = CaptureStep.category
        do {
            try configureAudio(&step)
            if onApproval != nil {
                let app = UIApplication.shared
                guard !Task.isCancelled, stage == .starting, app.applicationState == .background,
                      app.isProtectedDataAvailable, filter.isMicrophoneEnabled else { end(nil); return }
            }
            observeInterruptions()
            let config = SCStreamConfiguration()
            config.capturesAudio = false
            let points = filter.contentRect.size
            if pose?.folds == true || awaitsPose || points.width >= points.height {
                content = "\(Int(points.width.rounded()))x\(Int(points.height.rounded())) at \(filter.pointPixelScale)x"
            }
            if pose?.folds == true || awaitsPose {
                // Which screen this describes isn't certain, and the other one
                // may light up later (or control tunnel is still reading pose).
                // Take whole frames and find the lit screen in them.
            } else if points.width > 0, points.height > 0 {
                guard points.height > points.width else { end("请将 iPhone 竖直握持后再试。"); return }
                let scale = min(max(1, CGFloat(filter.pointPixelScale)), 2200 / points.height)
                config.width = max(2, Int((points.width * scale / 2).rounded()) * 2)
                config.height = max(2, Int((points.height * scale / 2).rounded()) * 2)
            }
            let output = PhoneMedia(pose: pose, awaitsPose: awaitsPose, pcm: pcm) { [weak self] message, diagnostic in
                Task { @MainActor in
                    guard let self, self.stage != .ended else { return }
                    self.streamError = diagnostic
                    self.end(message)
                }
            }
            let stream = SCStream(filter: filter, configuration: config, delegate: output)
            media = output
            capture = stream
            step = .microphone
            try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: output.audioQueue)
            step = .screen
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
                    if stage == .live && !hasFrame {
                        if unavailableSince == nil { unavailableSince = now }
                    } else {
                        unavailableSince = nil
                    }
                    // Folding switches one screen off and the other on.
                    let gap: TimeInterval = (pose?.folds == true || awaitsPose) ? 6 : 2
                    if (stage == .starting && now - start > 12) || now - (unavailableSince ?? now) > gap {
                        end("Screen sharing paused. Return to the app and try again.")
                        return
                    }
                    if stage == .live {
                        switch microphone.step(at: now, lastAudio: lastAudioAt) {
                        case .fine: break
                        case .reclaim: if !systemSpeech { Self.reclaim() }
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
            step = .stream
            try await stream.startCapture()
            guard stage == .starting else { try? await stream.stopCapture(); return }
            while stage == .starting {
                guard try await output.waitForTracks() else { return }
                try Task.checkCancellation()
                guard stage == .starting, UIApplication.shared.isProtectedDataAvailable else { end(nil); return }
                guard latestFrame != nil, lastAudioAt > 0 else { continue }
                stage = .live
                onReady?()
                return
            }
        } catch is CancellationError {
            end(nil)
        } catch {
            guard stage != .ended else { return }
            let code = (error as NSError).code
            failure = (step, code)
            end(step.message(code))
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
            Task { @MainActor in
                if let self, Self.audioOwner === self, self.stage != .ended { Self.reclaim() }
            }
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
        selection.continuation.finish()
        approved = nil
        onPicker = nil
        onApproval = nil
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
    var onPicker: (() -> Void)?
    var onApproval: (() throws -> Void)?
    let failure: (CaptureStep, Int)? = nil
    let systemSpeech = false
    func prepareControlPlayback(_ startPlayer: () -> Bool) -> Bool { false }
    func startApprovedCapture() async {}
    var onReady: (() -> Void)?
    var onEnd: ((String?) -> Void)?
    let hasFrame = false
    let geometrySerial: UInt64 = 0
    let latestFrame: CGImage? = nil
    func highResRegion(normalizedRect: CGRect) -> CGImage? { nil }
    let lastFrameAt: TimeInterval = 0
    let lastAudioAt: TimeInterval = 0
    let level: Float = 0
    let size: CGSize = .zero
    let pose: ScreenPose? = nil
    let awaitsPose = false
    let note: String? = nil
    init(pose: ScreenPose? = nil, awaitsPose: Bool = false, pcm: @escaping (Data) -> Void) { super.init() }
    func follow(_ pose: ScreenPose) {}
    func applyResolvedPose(_ pose: ScreenPose) async {}
    func watch(_ change: @escaping @Sendable () -> Void) {}
    func present() { onEnd?("Use a physical iPhone to share the screen and microphone.") }
    func stop() async { onReady = nil; onEnd = nil }
}
#endif
