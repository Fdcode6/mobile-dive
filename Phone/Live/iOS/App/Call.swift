import SwiftUI
import AVFAudio
import AppIntents
import UserNotifications

@MainActor final class Call: ObservableObject {
    enum Step { case idle, checkingMac, permission, choosing, connecting, starting, live, stopping }
    static let shared = Call()
    @Published private(set) var step = Step.idle
    @Published private(set) var config: LiveConfig?
    @Published private(set) var note = ""
    @Published private(set) var failedBeforeSharing = false
    @Published private(set) var detail = ""
    @Published private(set) var level = 0.0
    @Published private(set) var seconds = 0
    @Published private(set) var latency: Int?
    private var answersReceived = 0
    @Published private(set) var answer: String?
    @Published private(set) var answerAlerts = UserDefaults.standard.bool(forKey: "answerAlerts")
    @Published private(set) var alertsDenied = false
    private var alertRequest: UUID?
    private let alertID = "mobile-dive-answer"
    // Notification removal can block on a system service during cold launch.
    // Preserve clear / post order without blocking the first frame or the audio meter.
    private let notifications = DispatchQueue(label: "mobile-dive.answer-notifications")
    @Published var counter = 0
    @Published var settings = false
    @Published var shortcutPending = false
    private var waitingForRemoteControl: Bool?
    private var requested: UUID?
    private var link: LiveLink?
    private var probe: LiveLink?
    @Published private(set) var checking = false
    @Published private(set) var reachability = ""
    private var source: ScreenShare?
    private var poll: Timer?
    private var started = 0.0
    private var lastSignal = 0.0
    private var lastUI = 0.0
    private var pictureCount = 0, packetCount = 0
    private var listening = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    var isSharing: Bool { step == .starting || step == .live }
    var active: Bool { step != .idle }
    var reconnecting: Bool { isSharing && detail == LiveLink.recovering }
    private var recoveringSince: Double?

    func resetError() {
        guard !active, !note.isEmpty else { return }
        note = ""
        detail = ""
        failedBeforeSharing = false
        reachability = ""
    }

    private func pauseForRecovery() {
        guard isSharing else { return }
        if recoveringSince == nil { recoveringSince = now }
        listening = false
        latency = nil
        detail = LiveLink.recovering
        diagnostic()
    }

    var title: String {
        if reconnecting { return LiveLink.recovering }
        return switch step {
        case .idle: config == nil ? "Pair your Mac" : "Ready to talk"
        case .checkingMac, .connecting, .starting: "Warming up"
        case .permission: "Allow microphone"
        case .choosing: "Share your screen"
        case .live: detail == "Ending soon" ? "Ending soon" : "Listening"
        case .stopping: "Ending session"
        }
    }
    var caption: String {
        switch step {
        case .idle, .checkingMac, .connecting, .stopping: return ""
        case .permission: return "Allow microphone access to talk."
        case .choosing: return "Turn on Microphone and tap Share Entire Screen."
        case .starting:
            if reconnecting { return "Control paused" }
            return ""
        case .live: return detail == "Ending soon" ? "Speak to keep this session open." : ""
        }
    }

    init() {
        reload()
        diagnostic()
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isSharing else { return }
                self.end("Your microphone was interrupted. Start again when ready.")
            }
        }
        center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.end("Unlock your iPhone to start again.") }
        }
    }

    // An answer stays in memory until cleared, a new session or a pairing change.
    func clearAnswer() {
        answer = nil
        clearNotifications()
    }
    private func clearNotifications() {
        notifications.async { [alertID] in
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: [alertID])
            center.removeDeliveredNotifications(withIdentifiers: [alertID])
        }
    }
    private func checkAlerts() {
        Task { @MainActor in
            let auth = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard self.alertRequest == nil else { return }
            self.alertsDenied = auth == .denied
            if self.alertsDenied {
                self.answerAlerts = false
                UserDefaults.standard.set(false, forKey: "answerAlerts")
            }
        }
    }
    func setAnswerAlerts(_ enabled: Bool) {
        alertRequest = nil
        answerAlerts = false
        UserDefaults.standard.set(false, forKey: "answerAlerts")
        guard enabled else {
            clearNotifications()
            return
        }
        let token = UUID()
        alertRequest = token
        Task { @MainActor in
            let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) == true
            guard self.alertRequest == token else { return }
            self.alertRequest = nil
            self.answerAlerts = allowed
            self.alertsDenied = !allowed
            UserDefaults.standard.set(allowed, forKey: "answerAlerts")
        }
    }
    private func receiveAnswer(_ data: Data, from sender: LiveLink) {
        guard step == .live, let (id, message) = LiveAnswer.decode(data) else { return }
        answer = message
        answersReceived += 1
        diagnostic()
        sender.send(.status, LiveAnswer.receipt(id))
        if UIApplication.shared.applicationState == .active {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else if answerAlerts {
            let preview = message.count > 240 ? String(message.prefix(239)) + "…" : message
            notifications.async { [alertID] in
                let content = UNMutableNotificationContent()
                content.title = "Skydive"
                content.body = preview
                content.interruptionLevel = .active
                let request = UNNotificationRequest(identifier: alertID, content: content, trigger: nil)
                UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
            }
        }
    }

    func reload() {
        guard !active else { return }
        checkAlerts()
        do {
            let value = try Pairing.load()
            if value?.secret != config?.secret { clearAnswer() }
            config = value
        }
        catch { config = nil; note = "Couldn’t open the pairing. Unlock your phone and pair again." }
    }

    func checkConnection() {
        guard let config, !active, !checking else { return }
        checkMac(config, start: nil)
    }

    private func checkMac(_ config: LiveConfig, start id: UUID?) {
        let check = LiveLink(config: config, server: false, probe: true)
        probe = check
        checking = true
        reachability = "Warming up"
        check.onProbe = { [weak self, weak check] travel in
            DispatchQueue.main.async {
                guard let self, let check, self.probe === check else { return }
                self.checking = false
                self.probe = nil
                let route = travel ? "Tailscale" : "Wi-Fi"
                // Repeat only a read-only readiness check. Capture, microphone
                // permission and Skydive start are never retried here.
                if check.readiness == .reconnect, let id, self.requested == id,
                   self.step == .checkingMac {
                    self.waitingForRemoteControl = travel
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(1200))
                        guard let self, self.requested == id, self.step == .checkingMac else { return }
                        self.checkMac(config, start: id)
                    }
                    return
                }
                if let issue = check.readiness.correction(remote: travel) {
                    self.reachability = "Connected via \(route). " + issue
                    if let id, self.requested == id { self.end(issue) }
                } else {
                    self.reachability = check.readiness == .ready
                        ? "Connected via \(route). Mac controls and audio are ready."
                        : "Mac reached securely over \(route)."
                    if let id, self.requested == id { self.askForMic(id) }
                }
            }
        }
        check.onEnd = { [weak self, weak check] reason in
            DispatchQueue.main.async {
                guard let self, let check, self.probe === check else { return }
                self.checking = false
                self.reachability = reason
                self.probe = nil
                if let id, self.requested == id { self.end(reason) }
            }
        }
        check.start()
    }
    private func cancelCheck() {
        let current = probe
        probe = nil
        current?.stop()
        checking = false
        reachability = ""
    }

    func pair(_ config: LiveConfig) throws {
        guard !active else { return }
        cancelCheck()
        try Pairing.save(config)
        clearAnswer()
        self.config = config
        note = ""
    }
    func forget() throws {
        guard !active else { return }
        cancelCheck()
        try Pairing.forget()
        clearAnswer()
        config = nil
        note = ""
    }

    func toggle() {
        if active { end(); return }
        cancelCheck()
        reload()
        guard let config else { settings = true; return }
        let id = UUID()
        requested = id
        failedBeforeSharing = false
        note = ""
        detail = ""
        counter = 0
        seconds = 0
        listening = false
        packetCount = 0
        answersReceived = 0
        pictureCount = 0
        latency = nil
        waitingForRemoteControl = nil
        step = .checkingMac
        diagnostic()
        checkMac(config, start: id)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(18))
            guard let self, self.requested == id, self.step == .checkingMac else { return }
            if let remote = self.waitingForRemoteControl {
                self.end(VoiceReadiness.controlUnavailable(remote: remote))
            } else {
                self.end(LiveLink.unreachable(remote: config.hasTailscale))
            }
        }
    }

    private func askForMic(_ id: UUID) {
        guard requested == id, step == .checkingMac else { return }
        guard UIApplication.shared.applicationState != .background else {
            end("Return to Mobile Dive and start again.")
            return
        }
        step = .permission
        diagnostic()
        Task { @MainActor in
            let granted = await AVAudioApplication.requestRecordPermission()
            guard requested == id, step == .permission else { return }
            guard granted else { end("Allow microphone access in Settings → Apps → Mobile Dive."); return }
            guard UIApplication.shared.applicationState != .background else {
                end("Return to Mobile Dive and start again.")
                return
            }
            step = .choosing
            source = ScreenShare(owner: self)
            source?.present()
            diagnostic()
        }
    }

    func connect() {
        guard step == .choosing, let config else { return }
        step = .connecting
        let client = LiveLink(config: config, server: false)
        link = client
        client.onRecovery = { [weak self, weak client] connected in
            DispatchQueue.main.async {
                guard let self, let client, self.link === client else { return }
                if connected {
                    self.source?.requestKeyframe()
                } else {
                    self.pauseForRecovery()
                }
            }
        }
        client.onConnected = { [weak self, weak client] in
            Task { @MainActor in
                guard let self, let client, self.link === client, let share = self.source else { return }
                client.send(.status, LiveAnswer.support)
                self.clearAnswer()
                self.step = .starting
                self.started = self.now
                self.lastSignal = self.started
                self.diagnostic()
                do {
                    try await share.start(client)
                    guard self.link === client else { return }
                    UIApplication.shared.isIdleTimerDisabled = true
                    self.startPoll()
                } catch {
                    if self.link === client { self.end("Couldn’t start sharing (\((error as NSError).code)). Check your microphone and try again.") }
                }
            }
        }
        client.onMessage = { [weak self, weak client] kind, data in
            Task { @MainActor in
                guard let self, let client, self.link === client else { return }
                switch kind {
                case .answer: self.receiveAnswer(data, from: client)
                case .requestKeyframe: self.source?.requestKeyframe()
                case .status:
                    let status = String(decoding: data.prefix(360), as: UTF8.self)
                    if status == LiveLink.recovering { self.pauseForRecovery(); return }
                    self.detail = status
                    if (status == "Listening" || status == "Ending soon"), !self.listening {
                        if let paused = self.recoveringSince, self.now - paused >= LiveLink.recoveryWindow {
                            self.end(LiveLink.recoveryFailed)
                            return
                        }
                        self.recoveringSince = nil
                        self.listening = true
                        self.step = .live
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }
                default: break
                }
            }
        }
        client.onMetrics = { [weak self, weak client] stats in
            Task { @MainActor in
                guard let self, let client, self.link === client else { return }
                self.latency = stats.rttMs > 0 ? stats.rttMs : nil
            }
        }
        client.onEnd = { [weak self, weak client] reason in
            Task { @MainActor in
                guard let self, let client, self.link === client else { return }
                let transient = ["", LiveLink.recovering, "Warming up", "Listening", "Ending soon", "Starting Skydive…", "Connecting…"]
                self.end(transient.contains(self.detail) ? reason : self.detail)
            }
        }
        client.start()
        diagnostic()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(45))
            if link === client && step != .live { end("Open Mobile Dive and Skydive on your Mac, then try again.") }
        }
    }

    private func startPoll() {
        poll = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.source?.poll() }
        }
    }
    func received(video: Double, audio: Double, peak: Float, frames: Int, packets: Int) {
        guard isSharing else { return }
        let time = now
        if peak > 0 { lastSignal = time }
        let levelNow = min(1, max(0, (20 * log10(max(0.00001, Double(peak))) + 58) / 48))
        level = max(level * 0.59, levelNow)
        pictureCount = frames
        packetCount = packets
        let elapsed = Int(time - started)
        if elapsed != seconds { seconds = elapsed }
        if time - lastUI > 2 { diagnostic(); lastUI = time }
        if let paused = recoveringSince, time - paused >= LiveLink.recoveryWindow {
            end(LiveLink.recoveryFailed)
            return
        }
        let grace = step == .live ? LiveLink.recoveryWindow : 5
        if time - max(audio, started) > grace || time - lastSignal > max(12, grace) {
            end("The microphone stopped delivering sound. Close other screen viewers and try again.")
        } else if time - max(video, started) > grace {
            end("Screen updates stopped. Return to portrait view and try again.")
        }
    }

    func end(_ message: String = "") {
        guard active, step != .stopping else { return }
        requested = nil
        failedBeforeSharing = !isSharing && !message.isEmpty
        cancelCheck()
        step = .stopping
        recoveringSince = nil
        listening = false
        note = ["Session ended.", "Ended from Mac", "Voice ended", "cancelled", "Screen sharing ended."].contains(message) ? "" : message
        poll?.invalidate()
        poll = nil
        link?.stop()
        link = nil
        level = 0
        UIApplication.shared.isIdleTimerDisabled = false
        let old = source
        source = nil
        Task { @MainActor in
            await old?.stop()
            step = .idle
            diagnostic()
        }
    }

    /// A single private, replaceable setup diagnostic. Never include voice,
    /// frames, user text, labels, peer addresses or session secrets.
    private func diagnostic() {
        let state: [String:Any] = ["phase": String(describing: step), "frames": pictureCount,
                                   "audioPackets": packetCount, "duration": seconds,
                                   "counter": counter, "listening": listening, "answers": answersReceived, "reconnecting": reconnecting]
        if let data = try? JSONSerialization.data(withJSONObject: state) {
            try? data.write(to: .documentsDirectory.appending(path: "live-status.json"),
                            options: [.atomic, .completeFileProtection])
        }
    }
}

struct ToggleLive: AppIntent {
    static var title: LocalizedStringResource = "Toggle Mobile Dive"
    static var description = IntentDescription("Start screen and microphone sharing, or end a live session.")
    static var supportedModes: IntentModes { [.foreground(.immediate)] }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @MainActor func perform() async throws -> some IntentResult {
        Call.shared.shortcutPending = true
        return .result()
    }
}

struct LiveShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ToggleLive(), phrases: [
            "Toggle \(.applicationName)", "Talk to \(.applicationName)",
        ], shortTitle: "Toggle Mobile Dive", systemImageName: "waveform")
    }
}
