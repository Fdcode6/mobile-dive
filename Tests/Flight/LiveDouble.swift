#if !targetEnvironment(simulator)
#error("Never build the isolated Flight doubles on a device")
#endif
import SwiftUI

// No account, browser, microphone, screen share, network or native input code.
struct AuthorizationPage: Identifiable {
    let url: URL
    let id = UUID()
}
struct LoginSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Button("Close offline sign-in") { dismiss() }.accessibilityIdentifier("test.closeLogin")
    }
}
@MainActor @Observable final class OfflineAccount {
    var browserURL: URL?
}
// The device self-check is not part of this target.
struct SelfCheckView: View {
    let kind: Int
    let model: FlightModel
    let live: FlightLive
    var body: some View {
        if kind == 1 {
            NavigationStack {
                FlightView(model: model).navigationTitle("Test one tap").navigationBarTitleDisplayMode(.inline)
            }.task { try? await Task.sleep(for: .milliseconds(500)); model.test() }
        } else {
            Color.white.sheet(isPresented: .constant(true)) { FaultSheet(fault: .notFound, report: FlightPath.sample(.notFound)) }
        }
    }
}
/// Stills of screens that otherwise need taps to reach.
enum SelfCheck {
    static var requested: Int? {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--test-open-tap") ? 1 : args.contains("--test-open-report") ? 2 : nil
    }
}

/// No key and no network here.
enum RouterVault { static func read() -> String? { nil } }
struct DoubaoConfig: Equatable {
    var arkKey: String
    var speechKey: String
    var appID: String = "2693381090"
    var speaker: String = "zh_female_vv_uranus_bigtts"
    var hasArk: Bool { !arkKey.isEmpty }
}
enum DoubaoTTSProtocol { static let defaultSpeaker = "zh_female_vv_uranus_bigtts" }
enum DoubaoVault { static func read() -> DoubaoConfig? { nil } }
enum RouterProbe {
    enum Outcome { case hit(seconds: Double), turned(pixels: Bool), missed, failed(String) }
    static func run(_ setup: RouterSetup) async -> Outcome { .hit(seconds: 1.2) }
}

/// The button in Control Center is not part of this target.
@MainActor enum ControlHost {
    static let setup = FlightModel(), live = FlightLive()
    static func press(_ target: CallDestination) async throws {}
    static func toggle() async throws -> Bool { false }
}

@MainActor final class FlightLive: ObservableObject {
    let account = OfflineAccount()
    let controls = CallControlSync(save: { _ in true }, reload: {}, requestIdleRead: { false }, idleWasRead: { true }, retry: {})
    let history = ChatHistory(persist: false)
    @Published var phase: SoloPhase = .idle
    @Published var userPaused = false
    @Published var working = false
    @Published var liveStep = ""
    @Published var networkPrompt: NetworkPrompt = .none
    @Published var brain = Brain.doubao
    func use(_ next: Brain) { brain = next }
    func togglePause() { userPaused.toggle() }
    func connect(key: String) async -> String? { "OpenRouter didn’t accept that key." }
    func connect(doubao: DoubaoConfig) async -> String? { "火山方舟未接受该 API Key。" }
    @Published var signedIn = ProcessInfo.processInfo.arguments.contains("--test-signed-in")
    @Published var signingIn = false
    @Published var fault: FlightFault? = ProcessInfo.processInfo.arguments.contains("--test-error") ? .vpnLost : nil
    var report: String { FlightPath.sample(fault) }
    var status = ""
    var level: Float = 0
    var events = 0
    var activeSeconds = 0
    var lastAnswer: String?
    @Published var ask: OwnerAsk?
    @Published var ownerWaitPrompt: String?
    func allow(_ yes: Bool) { ask = nil; lastAnswer = yes ? "You said yes." : "You said no." }
    func finishOwnerWait(resume: Bool) { ownerWaitPrompt = nil }
    func reply(_ words: String) -> Bool { lastAnswer = "You wrote: " + words; objectWillChange.send(); return true }
    @Published var needsPairing=false
    private var didRepair=false
    private var didFail=false
    @Published var installedHere=false
    @Published var checked=false
    var checking=false
    @Published var readyForLogin=false
    @Published var supportStep:SupportStep = .idle
    // Frozen presentation states for the disposable simulator. The production
    // target does not include this file or any launch-argument handlers.
    init() {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "--test-preview"), args.indices.contains(idx + 1) else { return }
        let state = args[idx + 1]
        let completed = ["ready", "warming", "sharing", "listening", "question", "asking", "reply", "interrupted"].contains(state)
        // Any entry of the catalogue, such as fault-31.
        if state.hasPrefix("fault-") {
            UserDefaults.standard.set(false, forKey:"flight.completedSetup")
            fault = FlightFault.all.first { state == "fault-\($0.code)" }
            precondition(fault != nil, "Unknown fault")
            if fault?.fix == .prepare { supportStep = .offer }
            return
        }
        UserDefaults.standard.set(completed, forKey:"flight.completedSetup")
        switch state {
        case "guest", "paired", "ready": break
        case "warming":
            phase = .waking
            status = "Starting the local connection…"
        case "sharing": phase = .sharing
        case "listening", "question", "asking":
            if state == "question" { lastAnswer = "The 7:30 and 8:15 tables are both free. Which one should I book?" }
            if state == "asking" { ask = OwnerAsk(["title": "Send “Running ten minutes late” to Sam in Messages"]) }
            phase = .live
            activeSeconds = 24
            level = 0.58
            events = 3
        case "reply":
            lastAnswer = "83 × 17 is 1,411."
        case "interrupted":
            activeSeconds = 24
            fault = .vpnLost
        case "reconnect":
            needsPairing = true
            fault = .pairingRejected
        case "prepare": supportStep = .offer
        case "preparing", "signing", "installing", "verifying":
            phase = .waking
            checking = true
            switch state {
            case "signing": supportStep = .signing
            case "installing": supportStep = .installing
            case "verifying": supportStep = .verifying
            default: supportStep = .downloading(65)
            }
        case "finished", "connect":
            installedHere = true
            checked = true
            readyForLogin = true
        default: preconditionFailure("Unknown preview state")
        }
    }

    func pairingChanged(){if needsPairing {didRepair=true}; fault=nil; needsPairing=false;readyForLogin=false;checked=false;supportStep = .idle}
    func checkConnection(){
        fault=nil
        if !didRepair && ProcessInfo.processInfo.arguments.contains("--test-repair") {
            needsPairing=true;fault = .pairingRejected
        } else if !didFail && ProcessInfo.processInfo.arguments.contains("--test-not-found") {
            didFail=true;fault = .notFound
        } else if ProcessInfo.processInfo.arguments.contains("--test-missing"){
            // The real app carries on into the download by itself.
            supportStep = .offer
            prepareControls()
        }else{
            checked=true; readyForLogin=true
        }
    }
    func prepareControls(){
        precondition(phase == .idle && supportStep == .offer)
        if ProcessInfo.processInfo.arguments.contains("--test-progress") {
            phase = .waking;checking=true;supportStep = .downloading(65)
            return
        }
        fault=nil;installedHere=true; supportStep = .idle;checked=true;readyForLogin=true
    }
    func foreground() {}
    func locked() { stop() }
    func continueTask(_ checkpoint: UUID) {}
    func start() {
        precondition(signedIn && !signingIn && phase == .idle)
        phase = .sharing
    }
    func stop() { phase = .idle;checking=false;supportStep = .idle }
    func signIn(_ next: Brain? = nil) {
        precondition(!signedIn && !signingIn && phase == .idle)
        if let next { use(next) }
        signingIn = true
        account.browserURL = URL(string: "about:blank")
    }
    func cancelSignIn() { signingIn = false; account.browserURL = nil }
    func signOut() { signedIn = false }
    func dismissError() { fault = nil }
    func clear() { lastAnswer = nil; checked = false; dismissError() }
}
