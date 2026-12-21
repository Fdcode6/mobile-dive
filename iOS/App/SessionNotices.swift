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

    static func local() -> SessionNotices {
        SessionNotices { event in
            guard UIApplication.shared.applicationState != .active,
                  UIApplication.shared.isProtectedDataAvailable else { return }
            let content = UNMutableNotificationContent()
            let key: String
            switch event {
            case .answer(let value):
                key = "answer"
                content.title = "Skydive"
                content.body = value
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
#endif
