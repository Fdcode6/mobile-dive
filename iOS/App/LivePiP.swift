import AVKit
import UIKit

/// 超紧凑的系统画中画（VideoCall PiP）实时字幕悬浮窗。
/// 不需要新 Bundle ID 或扩展，依赖已有 UIBackgroundModes: [audio]。
@MainActor final class LivePiP: NSObject, AVPictureInPictureControllerDelegate {
    private var controller: AVPictureInPictureController?
    private var contentVC: CaptionPiPViewController?
    private var sourceView: UIView?
    private var enabled = false

    func prepare() {
        guard SpeechChoice.captions, AVPictureInPictureController.isPictureInPictureSupported() else {
            stop()
            return
        }
        enabled = true
        guard let window = activeWindow() else { return }

        if let sourceView, sourceView.superview !== window {
            sourceView.removeFromSuperview()
            window.addSubview(sourceView)
            window.sendSubviewToBack(sourceView)
        }

        if controller == nil {
            let carrier = UIView(frame: CGRect(x: 0, y: 0, width: CaptionPiPViewController.size.width, height: CaptionPiPViewController.size.height))
            carrier.backgroundColor = UIColor.black.withAlphaComponent(0.01)
            carrier.alpha = 0.01
            carrier.isUserInteractionEnabled = false
            window.addSubview(carrier)
            window.sendSubviewToBack(carrier)
            sourceView = carrier

            let vc = CaptionPiPViewController()
            vc.loadViewIfNeeded()
            contentVC = vc

            let source = AVPictureInPictureController.ContentSource(
                activeVideoCallSourceView: carrier,
                contentViewController: vc
            )
            let pip = AVPictureInPictureController(contentSource: source)
            pip.delegate = self
            pip.canStartPictureInPictureAutomaticallyFromInline = true
            controller = pip
        } else {
            controller?.canStartPictureInPictureAutomaticallyFromInline = true
        }
        contentVC?.reset()
    }

    func startIfNeeded() {
        guard enabled, SpeechChoice.captions else { return }
        if controller == nil { prepare() }
        guard let controller, !controller.isPictureInPictureActive, controller.isPictureInPicturePossible else { return }
        controller.startPictureInPicture()
    }

    func updateHeard(_ text: String, final: Bool) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        contentVC?.updateHeard(clean, final: final)
    }

    func updateReply(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        contentVC?.updateReply(clean)
    }

    func setWorking(_ working: Bool) {
        contentVC?.setWorking(working)
    }

    func setStepNote(_ note: String) {
        contentVC?.setStepNote(note)
    }

    func setPaused(_ paused: Bool) {
        contentVC?.setPaused(paused)
    }

    func stop() {
        enabled = false
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        if let controller, controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        }
        controller = nil
        contentVC = nil
        sourceView?.removeFromSuperview()
        sourceView = nil
    }

    private func activeWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive })?
            .windows
            .first(where: \.isKeyWindow)
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        // 悬浮窗属于辅助反馈，启动失败绝不影响通话本身。
    }
}

private final class CaptionPiPViewController: AVPictureInPictureVideoCallViewController {
    // 降低宽高比到 ~2.3:1，避免 iOS 按最小高度把悬浮窗宽度拉满整屏；实际面积小一半左右。
    static let size = CGSize(width: 148, height: 64)

    private let card = UIView()
    private let dot = UIView()
    private let stateLabel = UILabel()
    private let textLabel = UILabel()
    private var paused = false
    private var working = false
    private var stepNote = ""

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = Self.size
        view.backgroundColor = .clear
        view.isOpaque = false

        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = UIColor(white: 0.05, alpha: 0.50)
        card.layer.cornerRadius = 12
        card.clipsToBounds = true

        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.layer.cornerRadius = 3
        dot.widthAnchor.constraint(equalToConstant: 6).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 6).isActive = true

        stateLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        stateLabel.textColor = UIColor(white: 0.96, alpha: 0.95)
        stateLabel.lineBreakMode = .byTruncatingTail

        let topRow = UIStackView(arrangedSubviews: [dot, stateLabel])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 4

        textLabel.font = .systemFont(ofSize: 10, weight: .regular)
        textLabel.textColor = UIColor(white: 0.92, alpha: 0.92)
        textLabel.numberOfLines = 1
        textLabel.lineBreakMode = .byTruncatingHead

        let stack = UIStackView(arrangedSubviews: [topRow, textLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 2
        stack.alignment = .fill

        view.addSubview(card)
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 2),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -2),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
        ])

        reset()
    }

    func reset() {
        loadViewIfNeeded()
        paused = false
        working = false
        stepNote = ""
        textLabel.text = "等待开口…"
        refreshStatus()
    }

    func updateHeard(_ text: String, final: Bool) {
        loadViewIfNeeded()
        let singleLine = text.replacingOccurrences(of: "\n", with: " ")
        textLabel.lineBreakMode = .byTruncatingHead
        textLabel.text = (final ? "你：" : "…") + singleLine
    }

    func updateReply(_ text: String) {
        loadViewIfNeeded()
        let singleLine = text.replacingOccurrences(of: "\n", with: " ")
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.text = "AI：" + singleLine
    }

    func setWorking(_ value: Bool) {
        loadViewIfNeeded()
        working = value
        if !working { stepNote = "" }
        refreshStatus()
    }

    func setStepNote(_ note: String) {
        loadViewIfNeeded()
        stepNote = note
        working = true
        refreshStatus()
    }

    func setPaused(_ value: Bool) {
        loadViewIfNeeded()
        paused = value
        if paused { working = false; stepNote = "" }
        refreshStatus()
    }

    private func refreshStatus() {
        if paused {
            dot.backgroundColor = .systemOrange
            stateLabel.text = "已暂停"
        } else if working {
            dot.backgroundColor = .systemBlue
            stateLabel.text = stepNote.isEmpty ? "处理中…" : stepNote
        } else {
            dot.backgroundColor = .systemTeal
            stateLabel.text = "聆听中"
        }
    }
}
