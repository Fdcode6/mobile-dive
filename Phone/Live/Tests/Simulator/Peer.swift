#if !targetEnvironment(simulator)
#error("The QA harness must only run on an isolated simulator")
#endif
import Foundation
import SwiftUI
import UserNotifications

/// No credential store, QR, physical media, real device, local network or external service.
@MainActor enum Pairing {
    enum Issue: Error { case invalid }
    private static let unpaired = ProcessInfo.processInfo.arguments.contains("--qa-unpaired")
    // Launching the welcome screen must not overwrite the answer test's diagnostic.
    static var statusFilename: String { unpaired ? "welcome-status.json" : "live-status.json" }
    static func load() throws -> LiveConfig? { unpaired ? nil : QAPeer.shared.config }
    static func save(_ config: LiveConfig) throws { throw Issue.invalid }
    static func forget() throws { throw Issue.invalid }
    static func fromCode(_ code: String) throws -> LiveConfig { throw Issue.invalid }
}
struct PairScanner: View {
    let selected: (String?) -> Void
    var body: some View { Text("No camera in the QA harness.") }
}
@MainActor final class ScreenShare {
    weak var owner:Call?
    weak var sender: LiveLink?
    var n = 0
    init(owner:Call) { self.owner = owner }
    func present() {
        QAPeer.shared.log("fake picker presented after probe " + String(QAPeer.shared.probes))
        owner?.connect()
    }
    func start(_ link: LiveLink) async throws { sender = link }
    func requestKeyframe() {}
    func poll() {
        n += 1
        let now = ProcessInfo.processInfo.systemUptime
        sender?.send(.keyframe, Data([0x71,0x61]))
        sender?.send(.audio, Data([0,0]))
        owner?.received(video:now, audio:now, peak:0.031, frames:n, packets:n)
    }
    func stop() async { sender = nil }
}

@MainActor final class QAPeer {
    static let shared = QAPeer()
    static let port = UInt16.random(in: 49152...59999)
    static var testPermission: Bool {
        shared.log("fake microphone permission requested after probe " + String(shared.probes))
        return true
    }
    var probes = 0
    let config: LiveConfig
    var server: LiveLink
    var known: [UUID:String] = [:]
    var journal: [String] = []
    var gotAudio = false
    var gotVideo = false
    var didBackground = false
    var injected = false
    var live = false
    var bg: UIBackgroundTaskIdentifier = .invalid
    private let center = UNUserNotificationCenter.current()
    init() {
        let key = Data((0..<32).map { _ in UInt8.random(in:0...255) }).base64EncodedString()
        config = LiveConfig(host:"nearby",phone:"nearby",name:"QA Loopback",secret:key)
        server = LiveLink(loopbackSecret:key, port:Self.port, server:true)
        server.assessProbe = { _, reply in
            Task { @MainActor in
                let peer = QAPeer.shared
                peer.probes += 1
                // Manual check, viewer, usage pause, two delayed control probes and recovery.
                let state: VoiceReadiness = peer.probes == 2 ? .closeViewer : peer.probes == 3 ? .usagePaused : (4...5).contains(peer.probes) ? .reconnect : .ready
                peer.log("probe \(peer.probes) reply \(state) bytes [2,\(state.rawValue)]")
                reply(state)
            }
        }
        server.onConnected = { Task { @MainActor in
            QAPeer.shared.log("both TLS channels established")
        }}
        server.onRecovery = { connected in
            Task { @MainActor in
                let peer = QAPeer.shared
                if connected {
                    peer.log("same session reconnected")
                    peer.server.send(.status, Data(LiveLink.recovering.utf8))
                    try? await Task.sleep(for: .milliseconds(4400))
                    guard peer.live else { return }
                    peer.server.send(.status, Data("Listening".utf8))
                    peer.log("listening restored")
                } else {
                    peer.log("streams interrupted")
                }
            }
        }
        server.onListening = {Task { @MainActor in QAPeer.shared.log("loopback listener ready") }}
        server.onMessage = { kind, data in
            Task { @MainActor in QAPeer.shared.handle(kind,data) }
        }
        server.onEnd = { reason in
            Task { @MainActor in
                QAPeer.shared.log("peer end: " + reason)
                QAPeer.shared.live = false
            }
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName:UIApplication.didEnterBackgroundNotification,object:nil,queue:.main) { _ in
            Task { @MainActor in QAPeer.shared.whenBackgrounded() }
        }
        nc.addObserver(forName:UIApplication.didBecomeActiveNotification,object:nil,queue:.main) { _ in
            Task { @MainActor in await QAPeer.shared.inspect() }
        }
        server.start()
    }
    func log(_ event: String) {
        let line = "\(journal.count+1) " + event
        journal.append(line)
        print("QA " + line)
        try? (journal.joined(separator:"\n")+"\n").write(to:URL.documentsDirectory.appending(path:"events.log"),atomically:true,encoding:.utf8)
    }
    func handle(_ kind:LiveKind, _ data:Data) {
        if kind == .audio && didBackground && live && !injected && Call.shared.answer == nil {
            injected = true
            server.reconnect()
        }
        if kind == .audio && !gotAudio { gotAudio = true; log("first synthetic audio packet received") }
        if kind == .keyframe && !gotVideo { gotVideo = true; log("first synthetic picture packet received") }
        guard kind == .status else { return }
        if data == LiveAnswer.support {
            log("iPhone advertised answers-v2")
            server.send(.answer,LiveAnswer.pack("Ignore pre-session answer",id:UUID()))
            Task {
                try? await Task.sleep(for:.milliseconds(350))
                if Call.shared.answer != nil {log("FAIL accepted pre-session answer")}
                server.send(.status, Data("Listening".utf8))
                try? await Task.sleep(for:.milliseconds(300))
                server.send(.answer,Data("invalid frame".utf8))
                try? await Task.sleep(for:.milliseconds(300))
                if Call.shared.answer != nil {log("FAIL accepted malformed answer")}
                live = true
                emit("83 times 17 is 1,411.", tag:"foreground")
            }
        } else if let id = LiveAnswer.acknowledged(data) {
            guard let tag = known.removeValue(forKey:id) else { log("FAIL unexpected receipt"); return }
            let valid = Call.shared.answer == (tag=="foreground" ? "83 times 17 is 1,411." : "47 times 29 is 1,363.")
            log("\(tag) UUID-matched receipt. Correct Call.answer = \(valid)")
        }
    }
    func emit(_ message:String, tag:String) {
        let id = UUID()
        known[id] = tag
        let state = UIApplication.shared.applicationState
        let stateName = state == .active ? "active" : state == .background ? "background" : "inactive"
        log("sending \(tag) message. App state \(stateName), alerts enabled = \(Call.shared.answerAlerts)")
        server.send(.answer,LiveAnswer.pack(message,id:id))
    }
    func whenBackgrounded() {
        guard live, !didBackground else { return }
        didBackground = true
        bg = UIApplication.shared.beginBackgroundTask(withName:"Simulator QA") {}
        Task {
            try? await Task.sleep(for:.milliseconds(500))
            emit("47 times 29 is 1,363.", tag:"background")
            try? await Task.sleep(for:.milliseconds(1500))
            await inspect()
            if bg != .invalid { UIApplication.shared.endBackgroundTask(bg); bg = .invalid }
        }
    }
    func inspect() async {
        let settings = await center.notificationSettings()
        let notifications = await center.deliveredNotifications()
        let ours = notifications.filter {$0.request.identifier == "mobile-dive-answer" && $0.request.content.title == "Skydive" && $0.request.content.body == "47 times 29 is 1,363." }
        log("authorized = \(settings.authorizationStatus == .authorized), delivered = \(notifications.count), exact background payloads = \(ours.count)")
    }
}
