import Foundation
#if os(iOS)
import UIKit
import UserNotifications
#endif

enum SessionStep: Equatable { case failed, success, review }

/// One answer per utterance, even when ink streams in fragments.
/// Transient input failures are withdrawn when a follow-up action succeeds.
@MainActor final class SessionNotices {
    enum Event: Equatable {
        case answer(String), issue(String)
    }
    private let post: (Event) -> Void
    private let delay: Duration
    private let retryDelay: Duration
    private var queued: Task<Void,Never>?
    private var trouble: Task<Void,Never>?
    private var pending: String?
    private var delivered: String?
    private var warned = false
    private var reportedOutage = false
    private var lastIssue: TimeInterval?

    init(delay: Duration = .milliseconds(380), retryDelay: Duration = .seconds(20),
         post: @escaping (Event) -> Void) {
        self.delay = delay
        self.retryDelay = retryDelay
        self.post = post
    }

    func answer(_ raw: String) {
        let value = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(420))
        guard !value.isEmpty else { return }
        recovered()
        guard value != pending else { return }
        queued?.cancel()
        pending = value
        queued = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.flush()
        }
    }
    private func flush() {
        queued?.cancel()
        queued = nil
        defer { pending = nil }
        if let value = pending, delivered != value {
            delivered = value
            post(.answer(value))
        }
    }
    func recovered() {
        trouble?.cancel()
        trouble = nil
        warned = false
    }
    func stalled() {
        guard trouble == nil, !warned, !reportedOutage else { return }
        trouble = Task { [weak self, retryDelay] in
            do { try await Task.sleep(for: retryDelay) } catch { return }
            guard let self, !Task.isCancelled else {return}
            self.reportedOutage = true
            self.issue("Controls are still offline. Check your connection or stop sharing.")
        }
    }
    func issue(_ text: String) {
        trouble?.cancel()
        trouble = nil
        let now=ProcessInfo.processInfo.systemUptime
        guard !warned, lastIssue.map({now-$0 >= 60}) ?? true else { return }
        lastIssue=now
        warned = true
        post(.issue(text))
    }
    func finish(_ reason: String?) {
        recovered()
        flush()
        if let reason, !reason.isEmpty { post(.issue(reason)) }
        delivered = nil
        lastIssue = nil
        reportedOutage = false
        warned = false
    }
}

#if os(iOS)
extension SessionNotices {
    static func requestIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert])
    }

    static func local(_ desk: NoticeDesk, spoken: @escaping (String) -> Void) -> SessionNotices {
        SessionNotices { event in
            if case .answer(let value) = event { spoken(value) }
            guard UIApplication.shared.applicationState != .active,
                  UIApplication.shared.isProtectedDataAvailable else { return }
            let content = UNMutableNotificationContent()
            let key: String
            switch event {
            case .answer(let value):
                key = "answer"
                let question = value.hasSuffix("?") || value.hasSuffix("？")
                // 已开启语音播报且已有灵动岛状态时，普通回复不再弹出顶部横幅遮挡界面；
                // 仅在提问需要回复或用户关闭了语音播报时才推送横幅。
                guard question || !SpeechChoice.aloud else { return }
                content.title = question ? "\(Brain.chosen.name) asks" : Brain.chosen.name
                content.body = value
                content.categoryIdentifier = NoticeDesk.reply
                if question { desk.asked() }
            case .issue(let message):
                key = "issue"
                content.title = "Mobile Dive"
                content.body = message
            }
            content.threadIdentifier = "mobile-dive-live"
            let request = UNNotificationRequest(identifier: "mobile-dive-" + key, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { _ in }
        }
    }
}

/// Lets the owner answer Skydive from any app. Only a tap on one of these
/// buttons counts, and only for the question that is open now. Skydive can't
/// act on the phone while its question waits, so it can't press them itself.
@MainActor final class NoticeDesk: NSObject, UNUserNotificationCenterDelegate {
    static let reply = "mobile-dive-reply"
    private static let consent = "mobile-dive-consent", asking = "mobile-dive-ask"
    private static let controlsActive = "mobile-dive-controls-active"
    private static let controlsPaused = "mobile-dive-controls-paused"
    private static let controlID = "mobile-dive-controls"
    var onChoice: ((UUID, Bool) -> Void)?
    var onReply: ((String) -> Void)?
    var onPause: (() -> Void)?
    var onResume: (() -> Void)?
    var onStop: (() -> Void)?
    /// A question went out, and no notification can show it.
    var onUnseen: (() -> Void)?
    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        center.delegate = self
        registerCategories()
    }
    private func registerCategories() {
        let answer = UNTextInputNotificationAction(identifier: "reply", title: L("Reply"), options: [.authenticationRequired],
            textInputButtonTitle: L("Send"), textInputPlaceholder: L("Your answer"))
        let stop = UNNotificationAction(identifier: "stop", title: L("End sharing"), options: [.destructive])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.reply, actions: [answer], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.consent, actions: [
                UNNotificationAction(identifier: "allow", title: L("Allow"), options: [.authenticationRequired]),
                UNNotificationAction(identifier: "deny", title: L("Don’t Allow"), options: [.destructive]),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.controlsActive, actions: [
                UNNotificationAction(identifier: "pause", title: L("Pause"), options: []),
                stop,
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.controlsPaused, actions: [
                UNNotificationAction(identifier: "resume", title: L("Resume"), options: []),
                stop,
            ], intentIdentifiers: []),
        ])
    }
    private func visible() async -> Bool {
        let settings = await center.notificationSettings()
        return settings.authorizationStatus == .authorized && settings.alertSetting == .enabled
    }
    /// True when the question is on screen as a notification.
    func show(_ ask: OwnerAsk) async -> Bool {
        guard await visible() else { return false }
        let content = UNMutableNotificationContent()
        content.title = "Allow this step?"
        content.body = ask.text
        content.categoryIdentifier = Self.consent
        content.threadIdentifier = "mobile-dive-live"
        content.userInfo = ["ask": ask.id.uuidString]
        return (try? await center.add(UNNotificationRequest(identifier: Self.asking, content: content, trigger: nil))) != nil
    }
    func withdraw() {
        center.removeDeliveredNotifications(withIdentifiers: [Self.asking])
        center.removePendingNotificationRequests(withIdentifiers: [Self.asking])
    }
    /// Quiet persistent Notification Center controls: Pause/Resume and End sharing.
    func showControls(paused: Bool) async {
        registerCategories()
        guard await visible() else { return }
        let content = UNMutableNotificationContent()
        content.title = paused ? L("Paused") : L("I’m listening")
        content.body = paused
            ? L("Screen share is still on. Tap Resume when ready.")
            : L("Pull down actions to pause or end sharing.")
        content.categoryIdentifier = paused ? Self.controlsPaused : Self.controlsActive
        content.threadIdentifier = "mobile-dive-live"
        content.interruptionLevel = .passive
        let request = UNNotificationRequest(identifier: Self.controlID, content: content, trigger: nil)
        _ = try? await center.add(request)
    }
    func withdrawControls() {
        center.removeDeliveredNotifications(withIdentifiers: [Self.controlID])
        center.removePendingNotificationRequests(withIdentifiers: [Self.controlID])
    }
    func asked() { Task { if await !visible() { onUnseen?() } } }

    /// iOS ends the app if this is finished anywhere but the main thread. An
    /// `async` version finishes on a background one, so it has to be this form.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let action = response.actionIdentifier
        let id = (response.notification.request.content.userInfo["ask"] as? String).flatMap(UUID.init)
        let words = (response as? UNTextInputNotificationResponse)?.userText
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                switch action {
                case "allow": if let id { self.onChoice?(id, true) }
                case "deny": if let id { self.onChoice?(id, false) }
                case "reply": if let words { self.onReply?(words) }
                case "pause": self.onPause?()
                case "resume": self.onResume?()
                case "stop": self.onStop?()
                default: break
                }
            }
            done()
        }
    }
}
#endif
