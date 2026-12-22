import AVFAudio
import SwiftUI
import UIKit

/// A single owner-initiated path from local setup to live sharing. Opening a
/// sheet, closing Safari or returning from Settings never starts a session.
struct LiveView: View {
    @ObservedObject var model: FlightLive
    @ObservedObject var setup: FlightModel
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var sheet: Panel?
    @State private var page: AuthorizationPage?
    @State private var afterSheet: FollowUp?
    @State private var showTest = false
    @State private var confirmLogout = false
    @AppStorage("flight.completedSetup") private var completedSetup = false
    @State private var pendingCheck = false
    @State private var draft = ""
    @FocusState private var writing: Bool
    @State private var micDenied = AVAudioApplication.shared.recordPermission == .denied

    private enum FollowUp { case signIn, pair, test, check, guide }
    private enum Panel: String, Identifiable {
        case settings = "Settings"
        case help = "How it works"
        case answer = "Answer"
        var id: String { rawValue }
    }

    private var idle: Bool {
        model.phase == .idle && !model.signingIn && !setup.busy && !setup.pairing
    }
    private var shouldCheck: Bool {
        setup.paired && !model.signedIn && !model.readyForLogin
    }
    private var guided: Bool {
        guard !live else { return false }
        if model.supportStep != .idle { return true }
        guard model.phase == .idle || model.checking else { return false }
        return !completedSetup || !setup.paired || !model.signedIn || model.needsPairing || setup.repairSuggested
    }
    private var live: Bool { model.phase == .live }
    private var interrupted: Bool { idle && model.fault != nil }
    private var level: Double {
        model.level.isFinite ? max(0, min(1, Double(model.level))) : 0
    }
    private var paused: Bool { sheet != nil || page != nil || showTest || scene != .active }
    private var answer: String? {
        guard idle, setup.paired, model.signedIn, !interrupted, !micDenied,
            let text = model.lastAnswer, !text.isEmpty
        else { return nil }
        return text
    }
    /// What Skydive said last, while the call is open.
    private var said: String? {
        guard live, model.ask == nil, let text = model.lastAnswer, !text.isEmpty else { return nil }
        return text
    }
    private func send() {
        let words = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, model.reply(words) else { return }
        draft = ""
        writing = false
    }
    private var elapsed: String {
        String(format: "%d:%02d", model.activeSeconds / 60, model.activeSeconds % 60)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header.padding(.horizontal, 18).padding(.top, 6)
                if guided {
                    FlightGuide(
                        model: model, device: setup,
                        finish: {
                            pendingCheck = false
                            model.dismissError()
                            completedSetup = true
                        }, test: { showTest = true })
                } else {
                    ScrollView {
                        VStack(spacing: 32) {
                            orb
                            message
                            if typeSize.isAccessibilitySize { disclosure }
                        }
                        .frame(maxWidth: 390).frame(maxWidth: .infinity)
                        .padding(.horizontal, 22).padding(.vertical, 18)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .defaultScrollAnchor(.center, for: .alignment)
                    VStack(spacing: 14) {
                        action
                        if !typeSize.isAccessibilitySize { disclosure }
                    }
                    .frame(maxWidth: 370)
                    .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 16)
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(FlightPalette.ink)
            .background { FlightSky() }
            .animation(reduced ? nil : .smooth(duration: 0.32), value: model.phase)
            .toolbar(.hidden, for: .navigationBar)
            // The touch probe requires its window's root controller to be free
            // of presented controllers. Push it only after the sheet is gone.
            .navigationDestination(isPresented: $showTest) {
                FlightView(model: setup)
                    .navigationTitle("Local controls")
                    .navigationBarTitleDisplayMode(.inline)
                    .navigationBarBackButtonHidden(setup.busy || setup.pairing)
                    .toolbar(.visible, for: .navigationBar)
            }
        }
        .preferredColorScheme(.light)
        .tint(FlightPalette.action)
        .sheet(item: $sheet, onDismiss: finishSheet) { panel in
            NavigationStack {
                Group {
                    switch panel {
                    case .settings: settings
                    case .help: help
                    case .answer:
                        ScrollView {
                            Text(verbatim: answer ?? "").font(.title3).foregroundStyle(FlightPalette.ink)
                                .lineSpacing(5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(24).textSelection(.enabled).privacySensitive()
                        }
                    }
                }
                .navigationTitle(panel.rawValue)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", systemImage: "checkmark") { sheet = nil }
                            .accessibilityIdentifier("flight.done")
                    }
                }
            }
            .presentationDragIndicator(.visible)
            .presentationDetents(
                panel == .answer && !typeSize.isAccessibilitySize ? [.medium, .large] : [.large])
        }
        .onChange(of: setup.paired) { _, paired in
            model.pairingChanged()
            pendingCheck = paired
            completedSetup = false
        }
        .onAppear {
            // Setup often ends in a restart. Pick it up where it stopped.
            if setup.paired && !completedSetup { pendingCheck = true }
        }
        .onChange(of: setup.pairingRevision) { _, _ in
            // A successful replacement keeps paired == true. It must still
            // invalidate the previous session and verify the new trust.
            model.pairingChanged()
            completedSetup = false
            pendingCheck = true
        }
        .onChange(of: model.needsPairing) { _, needed in
            if needed { completedSetup = false }
        }
        .task(id: pendingCheck && scene == .active && idle && sheet == nil && !showTest) {
            guard pendingCheck, setup.paired, scene == .active, idle, sheet == nil, !showTest else { return }
            // Returning from Settings can produce more than one activation.
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard pendingCheck, setup.paired, scene == .active, idle, sheet == nil, !showTest,
                UIApplication.shared.isProtectedDataAvailable
            else { return }
            pendingCheck = false
            model.checkConnection()
        }
        .onChange(of: model.supportStep) { _, step in
            if step == .offer { completedSetup = false }
        }
        .onChange(of: scene) { _, phase in
            if phase == .active { micDenied = AVAudioApplication.shared.recordPermission == .denied }
        }
        .onChange(of: model.account.browserURL) { _, url in
            page = url.map { AuthorizationPage(url: $0) }
        }
        .sheet(
            item: $page,
            onDismiss: {
                if model.account.browserURL != nil { model.cancelSignIn() }
            }
        ) { login in
            LoginSheet(url: login.url).ignoresSafeArea()
        }
    }

    private var header: some View {
        HStack {
            tool(.settings, "slider.horizontal.3")
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                FlightPointer().fill(FlightPalette.ink).frame(width: 20, height: 20).accessibilityHidden(true)
                Text("Mobile Dive").font(.title3.weight(.bold)).tracking(-0.65)
                    .lineLimit(1).minimumScaleFactor(0.72).accessibilityAddTraits(.isHeader)
            }.padding(.trailing, 5)
            Spacer(minLength: 4)
            if guided && setup.paired && model.signedIn && model.supportStep != .offer && !model.needsPairing
                && !setup.repairSuggested
            {
                Button {
                    pendingCheck = false
                    model.dismissError()
                    completedSetup = true
                } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).frame(
                        width: 46, height: 46)
                }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: Circle())
                    .disabled(!idle).opacity(idle ? 1 : 0).accessibilityHidden(!idle)
                    .accessibilityLabel("Close setup").accessibilityIdentifier("flight.skip")
            } else {
                tool(.help, "info")
            }
        }.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
    private func tool(_ panel: Panel, _ icon: String) -> some View {
        Button {
            sheet = panel
        } label: {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(width: 46, height: 46)
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: Circle())
        .disabled(!idle).opacity(idle ? 1 : 0).accessibilityHidden(!idle)
        .accessibilityLabel(panel.rawValue)
        .accessibilityIdentifier(panel == .settings ? "flight.settings" : "flight.help")
    }
    private var orb: some View {
        let size: CGFloat = typeSize.isAccessibilitySize ? 108 : answer != nil || interrupted ? 136 : live && (said != nil || model.ask != nil) ? 116 : 187
        return FlightCloud(
            symbol: interrupted ? "exclamationmark" : nil,
            level: level, live: live, moving: !idle, paused: paused
        )
        .frame(width: size, height: size)
        .padding(.bottom, 10)
        .contentShape(Circle())
        .onTapGesture { if interrupted { model.dismissError() } }
    }

    private var headline: String {
        if setup.pairing || setup.busy { return setup.title }
        if model.signingIn { return "Finish signing in" }
        switch model.phase {
        case .idle:
            if interrupted, let fault = model.fault { return fault.title }
            if !setup.paired { return setup.title.isEmpty ? "Your iPhone, by voice" : setup.title }
            if model.checked { return "Controls verified" }
            if shouldCheck { return "Check iPhone controls" }
            if !model.signedIn { return "Connect your account" }
            if micDenied { return "Microphone is off" }
            return "Ready when you are"
        case .waking, .connecting: return model.checking ? "Checking controls" : "Warming up"
        case .sharing: return "Share your screen"
        case .live: return model.ask == nil ? "I’m listening" : "Allow this step?"
        case .testing: return "Checking controls"
        case .stopping: return model.status.isEmpty ? "Ending session" : "Warming up"
        }
    }
    private var detail: String {
        if setup.pairing || setup.busy { return setup.info }
        if model.signingIn { return "Return here after approving in Safari." }
        if interrupted { return model.fault?.message ?? "" }
        if !model.status.isEmpty && model.phase != .idle { return model.status }
        switch model.phase {
        case .idle:
            if !setup.paired {
                return setup.info.isEmpty
                    ? "Join trusted Wi-Fi. Pair this iPhone to let Skydive tap, swipe and type." : setup.info
            }
            if shouldCheck { return "Check that iOS can open apps and handle taps before you sign in." }
            if !model.signedIn { return "This iPhone is ready. Connect your account to use Skydive." }
            if micDenied { return "Allow microphone access for Mobile Dive in Settings." }
            if model.checked { return "Your iPhone is ready. The local VPN is off." }
            return "Speak when the Home Screen appears."
        case .sharing: return "Turn on Microphone, choose Share Entire Screen, then close the panel."
        case .live: return "Use any app while I work. Come back here to reply or stop."
        case .waking, .connecting: return "Keep Mobile Dive open."
        case .testing: return "Keep this screen visible."
        case .stopping: return "Closing the microphone and screen share."
        }
    }
    @ViewBuilder private var message: some View {
        VStack(spacing: 10) {
            if let answer {
                Button {
                    sheet = .answer
                } label: {
                    VStack(spacing: 16) {
                        Text(verbatim: answer).lineLimit(4).font(.title2.weight(.semibold))
                            .foregroundStyle(FlightPalette.ink).privacySensitive()
                        Label("View answer", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(FlightPalette.action)
                    }
                    .padding(.horizontal, 24).padding(.vertical, 20)
                    .background(.white.opacity(0.77), in: RoundedRectangle(cornerRadius: 28))
                    .overlay(RoundedRectangle(cornerRadius: 28).stroke(.white, lineWidth: 1))
                }.accessibilityIdentifier("flight.answer")
            } else {
                Text(headline).font(.largeTitle.weight(.bold)).tracking(-1.15)
                    .accessibilityAddTraits(.isHeader)
                if let ask = model.ask, live {
                    consent(ask)
                } else if let said {
                    Text(verbatim: said).font(.title3.weight(.medium)).lineSpacing(3).privacySensitive()
                        .padding(.horizontal, 20).padding(.vertical, 16)
                        .background(.white.opacity(0.77), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("flight.said")
                } else {
                    Text(detail).font(.body).foregroundStyle(FlightPalette.detail).lineSpacing(2)
                        .frame(maxWidth: 324).fixedSize(horizontal: false, vertical: true)
                }
                if interrupted, let fault = model.fault {
                    FaultSteps(fault: fault).padding(.top, 10)
                    HStack(spacing: 28) {
                        FaultDetailsButton(fault: fault, report: model.report)
                        Button("Dismiss", action: model.dismissError)
                            .frame(minHeight: 44).accessibilityIdentifier("flight.dismiss")
                    }
                } else if live {
                    HStack(spacing: 7) {
                        Circle().fill(FlightPalette.sea).frame(width: 7, height: 7)
                        Text(elapsed).font(.subheadline.weight(.semibold).monospacedDigit())
                    }.padding(.vertical, 7).padding(.horizontal, 12)
                        .foregroundStyle(FlightPalette.sea).background(.white.opacity(0.85), in: Capsule())
                }
            }
        }
    }

    private func consent(_ ask: OwnerAsk) -> some View {
        VStack(spacing: 14) {
            Text(verbatim: ask.text).font(.title3.weight(.medium)).lineSpacing(3).privacySensitive()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("flight.ask")
            HStack(spacing: 12) {
                Button("Don’t Allow") { model.allow(false) }.buttonStyle(FlightButton(.quiet))
                    .accessibilityIdentifier("flight.deny")
                Button("Allow") { model.allow(true) }.buttonStyle(FlightButton())
                    .accessibilityIdentifier("flight.allow")
            }
        }
        .padding(18)
        .background(.white.opacity(0.77), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
    private var answering: some View {
        HStack(spacing: 8) {
            TextField("Reply to Skydive", text: $draft, axis: .vertical).lineLimit(1...4)
                .focused($writing).submitLabel(.send).multilineTextAlignment(.leading)
                .onChange(of: draft) { _, text in
                    if text.hasSuffix("\n") { send() }
                }
                .padding(.leading, 18).padding(.vertical, 12)
                .accessibilityIdentifier("flight.reply")
            Button(action: send) {
                Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 38, height: 38).background(FlightPalette.action, in: Circle())
                    .frame(width: 46, height: 46).contentShape(Circle())
            }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.35 : 1)
            .accessibilityLabel("Send").accessibilityIdentifier("flight.send").padding(.trailing, 4)
        }
        .background(.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(FlightPalette.ink.opacity(0.1), lineWidth: 1))
    }

    @ViewBuilder private var action: some View {
        if live && model.ask == nil { answering }
        if !idle {
            primary(
                live ? "Stop Skydive" : "Cancel", icon: live ? "stop.fill" : "xmark", id: "stop", secondary: true
            ) {
                if setup.pairing || setup.busy {
                    setup.stop()
                } else if model.signingIn {
                    model.cancelSignIn()
                } else {
                    model.stop()
                }
            }.disabled(model.phase == .stopping || model.supportStep == .installing)
        } else if interrupted, let fault = model.fault, fault.fix == .appSettings {
            primary("Open Settings", icon: "gearshape", id: "settings.open", perform: AppSettings.open)
        } else if interrupted, let fault = model.fault, fault.fix == .pair {
            primary("Pair again", icon: "link", id: "repair", perform: setup.pair)
        } else if !setup.paired {
            primary("Pair this iPhone", icon: "iphone", id: "pair", perform: setup.pair)
        } else if shouldCheck {
            primary("Check connection", icon: "checkmark.circle", id: "verify", perform: model.checkConnection)
        } else if !model.signedIn {
            primary("Connect ChatGPT", icon: "arrow.up.right", id: "connect", perform: model.signIn)
        } else if micDenied {
            primary("Open Settings", icon: "gearshape", id: "microphone", perform: AppSettings.open)
        } else {
            primary(interrupted ? "Try again" : "Start Skydive", icon: interrupted ? "arrow.clockwise" : "mic.fill",
                id: "start", perform: model.start)
        }
    }
    private func primary(
        _ name: String, icon: String, id: String, secondary: Bool = false,
        perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(
                    live ? Color(red: 1, green: 0.49, blue: 0.55) : secondary ? FlightPalette.ink : .white
                )
                .accessibilityHidden(true)
                Text(name)
            }
        }
        .buttonStyle(FlightButton(secondary && !live ? .quiet : .primary))
        .accessibilityIdentifier("flight." + id)
    }
    private var disclosure: some View {
        Group {
            if idle && !setup.paired {
                Text(
                    "Approve in Settings. Mobile Dive will check controls with a local VPN, which may disconnect another VPN."
                )
            } else if idle && shouldCheck {
                Text("This local VPN check can disconnect another VPN. No screen sharing or Skydive call.")
            } else if idle && !model.signedIn {
                Text("Independent app. Experimental sign-in opens in Safari and may be labeled Codex.")
            } else if idle && !micDenied {
                Text(
                    "OpenAI receives your full screen and voice. Skydive can control this iPhone. The local VPN may replace your current VPN."
                )
            }
        }.font(.footnote).foregroundStyle(FlightPalette.detail).lineSpacing(2).frame(maxWidth: 325)
    }

    private func finishSheet() {
        let action = afterSheet
        afterSheet = nil
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable,
            idle, !showTest, page == nil
        else { return }
        switch action {
        case .signIn: model.signIn()
        case .pair: setup.pair()
        case .guide:
            model.pairingChanged()
            completedSetup = false
        case .check: model.checkConnection()
        case .test: showTest = true
        case nil: break
        }
    }
    private func statusRow(_ title: String, icon: String, ready: Bool, yes: String, no: String) -> some View {
        LabeledContent {
            HStack(spacing: 6) {
                if ready { Image(systemName: "checkmark.circle.fill").accessibilityHidden(true) }
                Text(ready ? yes : no)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(ready ? FlightPalette.sea : FlightPalette.detail)
        } label: {
            Label(title, systemImage: icon).font(.body.weight(.medium))
        }
    }

    private func setting(_ text: String, icon: String, id: String, next: FollowUp) -> some View {
        Button {
            afterSheet = next
            sheet = nil
        } label: {
            HStack {
                Label(text, systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }.contentShape(Rectangle())
        }.accessibilityIdentifier("flight." + id)
    }

    private var settings: some View {
        Form {
            Section {
                statusRow(
                    "ChatGPT", icon: "person.crop.circle", ready: model.signedIn, yes: "Connected",
                    no: "Signed out")
                if model.signedIn {
                    Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        confirmLogout = true
                    }
                    .confirmationDialog(
                        "Sign out of Mobile Dive?", isPresented: $confirmLogout, titleVisibility: .visible
                    ) {
                        Button("Sign out", role: .destructive, action: model.signOut)
                    }
                    .accessibilityIdentifier("flight.logout")
                } else if setup.paired && model.readyForLogin {
                    setting("Connect ChatGPT", icon: "arrow.up.right", id: "account", next: .signIn)
                }
            } footer: {
                Text(
                    "Calls use your ChatGPT allowance. Mobile Dive is independent. Experimental sign-in may appear as Codex."
                )
            }
            Section {
                statusRow("This iPhone", icon: "iphone", ready: setup.paired, yes: "Paired", no: "Not paired")
                setting("Setup guide", icon: "book", id: "guide", next: .guide)
                if setup.paired {
                    setting("Pair again", icon: "link", id: "settings.repair", next: .pair)
                    setting(
                        "Check connection", icon: "antenna.radiowaves.left.and.right", id: "check", next: .check)
                    setting("Test one tap", icon: "hand.tap", id: "test", next: .test)
                } else {
                    setting("Pair this iPhone", icon: "link", id: "settings.pair", next: .pair)
                }
            } footer: {
                if setup.paired {
                    Text(
                        "Checks use a local VPN that may disconnect another VPN. No screen sharing or call."
                    )
                } else {
                    Text("Start pairing on trusted Wi-Fi, then open Developer Mode in Settings.")
                }
            }
            Section {
                Button("Notifications", systemImage: "bell") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            } footer: {
                Text("Answers and issues can appear while you use other apps. Choose when iOS shows previews in Notifications.")
            }
        }
        .environment(\.defaultMinListRowHeight, 52)
        .scrollContentBackground(.hidden)
        .background(FlightPalette.sheet.ignoresSafeArea())
    }

    private func tip(_ title: String, _ icon: String, _ content: String) -> some View {
        DisclosureGroup {
            Text(content).font(.callout).lineSpacing(3).foregroundStyle(FlightPalette.detail)
                .fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
        } label: {
            Label(title, systemImage: icon).font(.body.weight(.medium))
        }
    }

    private var help: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Try saying", systemImage: "mic.fill")
                        .foregroundStyle(FlightPalette.action).font(.subheadline.weight(.semibold))
                    Text("“Open Calculator and calculate 47 times 29.”")
                        .font(.title2.weight(.semibold)).tracking(-0.55).foregroundStyle(FlightPalette.ink)
                }.padding(.vertical, 10)
            }.listRowBackground(
                LinearGradient(
                    colors: [.white, Color(red: 0.84, green: 0.98, blue: 1)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            Section("Get started") {
                tip(
                    "Pair your iPhone", "link",
                    "On trusted Wi-Fi, tap Pair this iPhone and allow Local Network. In Settings → Privacy & Security → Developer Mode, select Mobile Dive. If Developer Mode isn’t listed, wait 10 seconds while Mobile Dive is pairing and reopen Settings. If you need to turn it on, restart, confirm after unlocking and pair again."
                )
                tip(
                    "Prepare controls", "iphone",
                    "Approve the local VPN. If prompted, tap Download and install and keep Mobile Dive open. The local VPN may disconnect another VPN. Reconnect it afterward if needed."
                )
                tip(
                    "Connect ChatGPT", "person.crop.circle",
                    "After controls are verified, tap Connect ChatGPT. Safari may show Codex for this independent app’s experimental sign-in."
                )
                tip(
                    "Start a call", "mic",
                    "Tap Start Skydive. Turn on the microphone and share your entire screen. Dismiss the sharing panel. Speak when Home appears."
                )
                tip(
                    "Use cellular data", "cellularbars",
                    "iOS opens controls on Wi-Fi or in Airplane Mode, not on cellular alone. When asked, turn on Airplane Mode for a moment, then turn it off again. The session keeps working on cellular."
                )
                tip(
                    "Keep your own VPN", "lock.shield",
                    "iOS runs one VPN at a time, so Mobile Dive Local replaces yours during a call. If your VPN app can return 10.7.0.1 to this iPhone, Mobile Dive uses it instead and leaves it connected. Clash, sing-box and Surge support this. See Fix a problem for the setting."
                )
            }
            Section("Fix a problem") {
                Link(destination: FlightFault.guide) {
                    Label("Troubleshooting guide", systemImage: "wrench.and.screwdriver").font(.body.weight(.medium))
                }
                Text("Every problem shows a code such as MD-31. Tap Details for steps and a report you can share.")
                    .font(.callout).foregroundStyle(FlightPalette.detail)
            }
            Section("Stay in control") {
                Text(
                    "Your entire screen and voice go to OpenAI, including app switches and notifications. Keep sensitive information offscreen."
                )
                Text("To answer Skydive, speak, reply to its notification or come back here. To stop, tap the sharing indicator at the top of the screen or Stop Skydive here.")
            }.font(.callout).lineSpacing(2)
        }
        .environment(\.defaultMinListRowHeight, 50)
        .scrollContentBackground(.hidden)
        .background(FlightPalette.sheet.ignoresSafeArea())
    }
}
