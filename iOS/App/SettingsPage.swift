import AVFAudio
import SwiftUI
import UserNotifications

/// What to do once the page has closed. Setup needs the screen to itself.
enum SettingsStep { case signIn, router, pair, test, check, guide, forget }

enum ActionButton {
    static let steps = "In iPhone Settings, open Action Button, swipe to Shortcut and choose Mobile Dive, then Start a Call. Press it to start a call and again to end it. You can also say “Hey Siri, start Mobile Dive.”"
}

/// How answers sound. Kept on this phone.
enum SpeechChoice {
    static let speaks = "flight.speaks", better = "flight.betterVoice", listens = "flight.listensWhileSpeaking", captionsKey = "flight.captions"
    static var aloud: Bool {
        if let saved = UserDefaults.standard.object(forKey: speaks) as? Bool { return saved }
        // 本机打包内置了豆包语音密钥时，默认开启 Vivi 2.0 语音播报。
        let raw = (Bundle.main.object(forInfoDictionaryKey: "VolcSpeechAPIKey") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return !raw.isEmpty && !raw.hasPrefix("$(")
    }
    /// The microphone stays open while Mobile Dive speaks so owners can barge in (hardened DoubaoEcho filters speaker echo).
    static var open: Bool { UserDefaults.standard.object(forKey: listens) as? Bool ?? true }
    /// Compact Picture-in-Picture floating caption window showing live transcript & replies.
    static var captions: Bool { UserDefaults.standard.object(forKey: captionsKey) as? Bool ?? true }
}

struct SettingsPage: View {
    let paired: Bool
    let signedIn: Bool
    let canSignIn: Bool
    let brain: Brain
    let use: (Brain) -> Void
    let go: (SettingsStep) -> Void
    let signOut: () -> Void
    let close: () -> Void
    @Environment(\.scenePhase) private var scene
    @State private var microphone = AVAudioApplication.shared.recordPermission
    @State private var alerts: UNAuthorizationStatus?
    @State private var choosing = false
    @State private var mix = RouterSetup.saved
    @State private var doubao = RouterSetup.doubaoSaved
    /// iOS hasn't asked yet, or hasn't said.
    private var unknown: Bool { alerts == nil || alerts == .notDetermined }

    var body: some View {
        FlightPage(title: "Settings", close: close) {
            SettingsSummary(paired: paired, signedIn: signedIn, muted: microphone == .denied, brain: brain)
            FlightSection {
                Status(title: "This iPhone", icon: "iphone", hue: .sky, state: paired ? "Paired" : "Pair", good: paired,
                    id: "settings.pair") { go(.pair) }
                Button { choosing = true } label: {
                    FlightRow(title: "Your AI", note: "\(brain.isDoubao ? "豆包（\(doubao.hands.name) · \(doubao.fast && doubao.hands.supportsDoubaoFast ? "高速" : "标准")）" : brain.routed ? "Your own mix with \(mix.hands.name)" : "Skydive by OpenAI")", icon: "sparkles", hue: .lilac) { RowArrow() }
                }
                .buttonStyle(RowButton()).accessibilityIdentifier("settings.brain")
                Status(title: LocalizedStringKey(brain.account), icon: "person.fill", hue: .mint, state: signedIn ? "Connected" : "Connect", good: signedIn,
                    id: "account") { go(canSignIn ? .signIn : paired ? .guide : .pair) }
                Status(title: "Microphone", note: microphone == .undetermined ? "iOS asks when you start your first call" : nil,
                    icon: "mic.fill", hue: .rose, state: microphone == .granted ? "On" : microphone == .denied ? "Turn on" : nil,
                    good: microphone == .granted ? true : microphone == .denied ? false : nil, leaves: true, id: "settings.mic",
                    action: AppSettings.open)
                Status(title: "Notifications", note: "So \(brain.name) can ask you things while you use other apps",
                    icon: "bell.fill", hue: .lilac,
                    state: alerts == .authorized ? "On" : unknown ? nil : "Turn on",
                    good: alerts == .authorized ? true : unknown ? nil : false, leaves: true, id: "notifications",
                    action: AppSettings.notifications)
            }
            SettingsVoice()
            SettingsLanguage()
            FlightSection {
                DisclosureGroup { Text(ActionButton.steps) } label: {
                    FlightRow(title: "Action button", note: "Start a call with one press", icon: "button.programmable", hue: .sky)
                }
                .disclosureGroupStyle(FlightDisclosure()).accessibilityIdentifier("flight.action")
            }
            if paired {
                FlightSection(title: "Something not working?",
                    footer: "Checks use a local VPN that may disconnect another VPN. No screen sharing or call.") {
                    Step(title: "Check connection", note: "See if this iPhone can be controlled", icon: "antenna.radiowaves.left.and.right",
                        hue: .sky, id: "check") { go(.check) }
                    Step(title: "Test one tap", note: "Watch Mobile Dive tap a target", icon: "hand.tap.fill", hue: .lilac, id: "test") { go(.test) }
                    Step(title: "Pair again", note: "If iOS stopped accepting this pairing", icon: "link", hue: .mint, id: "settings.repair") { go(.pair) }
                    Step(title: "Setup guide", note: "Go through setup from the start", icon: "list.bullet", hue: .rose, id: "guide") { go(.guide) }
                    Outside(title: "Fix a problem", note: "Look up a code such as MD-31", icon: "wrench.and.screwdriver.fill", hue: .sky,
                        link: FlightFault.guide)
                }
            } else {
                FlightSection(title: "Something not working?") {
                    Step(title: "Setup guide", note: "Go through setup from the start", icon: "list.bullet", hue: .rose, id: "guide") { go(.guide) }
                    Outside(title: "Fix a problem", note: "Look up a code such as MD-31", icon: "wrench.and.screwdriver.fill", hue: .sky,
                        link: FlightFault.guide)
                }
            }
            SettingsPrivacy(paired: paired, signedIn: signedIn, brain: brain, forget: { go(.forget) }, signOut: signOut)
            FlightSection(title: "About") {
                Outside(title: "GitHub", note: "PallavAg/mobile-dive", icon: "chevron.left.forwardslash.chevron.right", hue: .sky,
                    link: URL(string: "https://github.com/PallavAg/mobile-dive")!)
                Outside(title: "X", note: "@pallavmac", icon: "at", hue: .lilac, link: URL(string: "https://x.com/pallavmac")!)
            }
            Text("Mobile Dive \(Bundle.main.version)").font(.footnote).foregroundStyle(FlightPalette.detail)
                .frame(maxWidth: .infinity).textSelection(.enabled)
        }
        .sheet(isPresented: $choosing, onDismiss: { mix = .saved; doubao = .doubaoSaved }) {
            YourAIPage(brain: brain, use: use) { choosing = false }
        }
        .task(id: scene) {
            guard scene == .active else { return }
            microphone = AVAudioApplication.shared.recordPermission
            alerts = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }
}

/// The one answer most people open this page for.
private struct SettingsSummary: View {
    let paired: Bool
    let signedIn: Bool
    let muted: Bool
    let brain: Brain
    private var words: (title: LocalizedStringKey, note: LocalizedStringKey) {
        if !paired { return ("Set up this iPhone", "Pair it on Wi-Fi, then connect \(brain.account).") }
        if !signedIn { return ("Almost ready", "Connect \(brain.account) to start talking.") }
        if muted { return ("\(brain.name) can’t hear you", "Turn on the microphone to start talking.") }
        return ("Ready to go", "Start a call and say what you need.")
    }
    var body: some View {
        HStack(spacing: 16) {
            FlightCloud(symbol: paired && signedIn && !muted ? "checkmark" : nil, paused: true).frame(width: 74, height: 74)
            VStack(alignment: .leading, spacing: 3) {
                Text(words.title).font(.title2.weight(.bold)).tracking(-0.6).accessibilityAddTraits(.isHeader)
                Text(words.note).font(.subheadline).foregroundStyle(FlightPalette.detail)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 6).padding(.top, 4)
    }
}

/// Something that is either in order or one tap from it.
private struct Status: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    let icon: String
    let hue: FlightHue
    let state: LocalizedStringKey?
    /// Nil while there is nothing to say yet.
    let good: Bool?
    var leaves = false
    let id: String
    let action: () -> Void

    private var row: some View {
        FlightRow(title: title, note: good == true ? nil : note, icon: icon, hue: hue) {
            if let state {
                HStack(spacing: 6) {
                    if good == true { Image(systemName: "checkmark.circle.fill").accessibilityHidden(true) }
                    Text(state)
                    if good == false { RowArrow(leaves: leaves) }
                }
                .font(.subheadline.weight(.medium)).foregroundStyle(good == true ? FlightPalette.sea : FlightPalette.action)
            }
        }
    }
    var body: some View {
        if good == false {
            Button(action: action) { row }.buttonStyle(RowButton()).accessibilityIdentifier("flight." + id)
        } else {
            row.accessibilityElement(children: .combine)
        }
    }
}

private struct SettingsLanguage: View {
    @ObservedObject private var language = LanguageStore.shared
    var body: some View {
        FlightSection(title: "Language") {
            FlightRow(title: "Language", note: "\(language.current.label)", icon: "globe", hue: .sky) {
                Picker("Language", selection: $language.current) {
                    ForEach(AppLang.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(FlightPalette.action)
                .accessibilityIdentifier("settings.language")
            }
        }
    }
}

private struct SettingsVoice: View {
    @AppStorage(SpeechChoice.speaks) private var speaks = SpeechChoice.aloud
    @AppStorage(SpeechChoice.listens) private var listens = true
    @AppStorage(SpeechChoice.captionsKey) private var captions = true
    var body: some View {
        FlightSection(title: "Voice") {
            SpeakSwitch()
            if speaks {
                Switch(title: "Listen while speaking", note: "开启后外放也支持随时开口打断（已增强回声过滤）", icon: "ear.fill", hue: .rose, on: $listens)
            }
            Switch(title: "悬浮字幕窗（画中画）", note: "实时显示你说的话和 AI 回复，可拖动到角落", icon: "pip", hue: .sky, on: $captions)
        }
    }
}

/// Turning it on gets the voice ready. Nobody has to decide about that.
struct SpeakSwitch: View {
    @AppStorage(SpeechChoice.speaks) private var speaks = SpeechChoice.aloud
    private let voice = BetterVoice.shared
    var body: some View {
        Switch(title: "Speak replies", note: speaks ? LocalizedStringKey(voice.note) : "Hear the answers",
            icon: speaks ? "speaker.wave.2.fill" : "speaker.slash.fill", hue: .mint, on: $speaks)
            .monospacedDigit()
            .accessibilityIdentifier("flight.speak")
            .task(id: speaks) { if speaks { voice.get() } }
    }
}

struct Switch: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey
    let icon: String
    let hue: FlightHue
    @Binding var on: Bool
    var body: some View {
        FlightRow(title: title, note: note, icon: icon, hue: hue) {
            Toggle(title, isOn: $on).labelsHidden().tint(FlightPalette.sea)
        }
    }
}

private struct Step: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey
    let icon: String
    let hue: FlightHue
    let id: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            FlightRow(title: title, note: note, icon: icon, hue: hue) { RowArrow() }
        }
        .buttonStyle(RowButton()).accessibilityIdentifier("flight." + id)
    }
}

private struct Outside: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    let icon: String
    let hue: FlightHue
    let link: URL
    var body: some View {
        Link(destination: link) {
            FlightRow(title: title, note: note, icon: icon, hue: hue) { RowArrow(leaves: true) }
        }
        .buttonStyle(RowButton())
    }
}

private struct SettingsPrivacy: View {
    let paired: Bool
    let signedIn: Bool
    let brain: Brain
    let forget: () -> Void
    let signOut: () -> Void
    @State private var leaving = false
    @State private var removing = false
    var body: some View {
        FlightSection(title: "Account and privacy",
            footer: brain.routed
                ? "What your calls send and cost is under Your AI. Mobile Dive is an independent app."
                : "Calls use your ChatGPT allowance. Mobile Dive is an independent app. Its experimental sign-in may appear as Codex.") {
            Outside(title: "Privacy", note: "What is shared, and with whom", icon: "hand.raised.fill", hue: .lilac,
                link: URL(string: "https://mobile-dive.web.app/privacy")!)
            if signedIn {
                Button { leaving = true } label: {
                    FlightRow(title: "Sign out of \(brain.account)", icon: "rectangle.portrait.and.arrow.right", hue: .rose)
                }
                .buttonStyle(RowButton()).accessibilityIdentifier("flight.logout")
                .confirmationDialog("Sign out of Mobile Dive?", isPresented: $leaving, titleVisibility: .visible) {
                    Button("Sign out", role: .destructive, action: signOut)
                }
            }
            if paired {
                Button { removing = true } label: {
                    FlightRow(title: "Remove pairing", icon: "trash.fill", hue: .rose)
                }
                .buttonStyle(RowButton()).accessibilityIdentifier("flight.forget")
                .confirmationDialog("Remove the pairing and local VPN?", isPresented: $removing, titleVisibility: .visible) {
                    Button("Remove pairing", role: .destructive, action: forget)
                } message: {
                    Text("Skydive can’t control this iPhone until you pair again.")
                }
            }
        }
    }
}

private extension Bundle {
    var version: String {
        let read = { (key: String) in self.object(forInfoDictionaryKey: key) as? String ?? "" }
        return "\(read("CFBundleShortVersionString")) (\(read("CFBundleVersion")))"
    }
}
