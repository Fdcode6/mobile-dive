import AppIntents
import Observation

/// One press of the Action button, or a word to Siri. A second one ends the call.
/// It starts whichever AI its owner picked. Saved shortcuts keep the type's name.
struct StartSkydive: AppIntent {
    static let title: LocalizedStringResource = "Start a Call"
    static let description = IntentDescription("Opens Mobile Dive and starts a call. During a call, it ends the call.")
    /// The app has to be in front, because its owner approves sharing there.
    static var supportedModes: IntentModes { .foreground }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    func perform() async throws -> some IntentResult {
        await CallRequest.shared.ask()
        return .result()
    }
}

struct DiveShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartSkydive(),
            phrases: ["Start \(.applicationName)", "Start a call with \(.applicationName)", "Talk to \(.applicationName)"],
            shortTitle: "Start a Call",
            systemImageName: "mic.fill")
    }
    static let shortcutTileColor: ShortcutTileColor = .navy
}

/// Carries a press to the home screen, which may still be opening.
@MainActor @Observable final class CallRequest {
    static let shared = CallRequest()
    private(set) var asked: ContinuousClock.Instant?
    func ask() { asked = .now }
    /// True once for each press, and never for an old one.
    func take() -> Bool {
        defer { asked = nil }
        return asked.map { .now - $0 < .seconds(10) } ?? false
    }
}
