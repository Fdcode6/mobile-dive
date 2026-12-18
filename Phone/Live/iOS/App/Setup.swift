import SwiftUI
import AVFoundation
import VisionKit

enum SetupEntry { case settings, start, pair }

struct SetupSheet: View {
    @ObservedObject var call: Call
    let entry: SetupEntry
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("voice.glow") private var glow = true
    @AppStorage("setup.position") private var position = 0
    @State private var guide: SetupStep?
    @State private var focus: SetupStep?
    @State private var scanner = false
    @State private var requesting = false
    @State private var scanned: LiveConfig?
    @State private var proposed: LiveConfig?
    @State private var issue: ScanIssue?
    @State private var forget = false

    private var pages: [SetupStep] {
        if let focus { return [focus] }
        if entry == .settings { return SetupStep.allCases }
        return SetupStep.allCases.filter { $0 != .remote && $0 != .shortcut }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let guide {
                    GuidePage(step: guide, pages: pages, macName: call.config?.name,
                              hasRemote: call.config?.hasTailscale == true, reviewing: entry == .settings,
                              move: move, scan: beginScanner)
                } else {
                    settings
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DiveInk.base.ignoresSafeArea())
            .navigationTitle(guide == nil ? "Settings" : "Setup guide")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if guide != nil && entry == .settings {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Settings", systemImage: "chevron.left") { move(nil) }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onAppear {
            if entry == .start && guide == nil {
                guide = pages.first { $0.id == position } ?? .network
            } else if entry == .pair && guide == nil {
                guide = .pair
                beginScanner()
            }
        }
        .preferredColorScheme(.dark).tint(DiveInk.flare)
        .fontDesign(.rounded)
        .presentationDragIndicator(.visible)
        .fullScreenCover(isPresented: $scanner, onDismiss: handleScan) {
            ScannerScreen { payload in
                if let payload { scanned = try? Pairing.fromCode(payload) }
                scanner = false
            } cancel: {
                requesting = false
                scanner = false
            }
        }
        .alert("Pair with \(proposed?.name ?? "this Mac")?", isPresented: Binding(
            get: { proposed != nil }, set: { if !$0 { proposed = nil } }
        ), presenting: proposed) { config in
            Button("Pair") { pair(config) }
            Button("Cancel", role: .cancel) {}
        } message: { config in
            Text((call.config == nil ? "" : "This replaces your current pairing. ") +
                 "This Mac can see your screen, hear your voice and control your iPhone. Pair only if you trust it." +
                 (config.hasTailscale ? " This code includes remote access." : ""))
        }
        .alert("Pairing", isPresented: Binding(
            get: { issue != nil }, set: { if !$0 { issue = nil } }
        ), presenting: issue) { problem in
            if problem == .camera { Button("Open Settings", action: appSettings) }
            if problem == .code { Button("Scan again", action: beginScanner) }
            Button("Dismiss", role: .cancel) {}
        } message: { problem in Text(problem.rawValue) }
        .confirmationDialog("Forget this Mac?", isPresented: $forget, titleVisibility: .visible) {
            Button("Forget this Mac", role: .destructive) {
                do { try call.forget(); position = 0 }
                catch { self.issue = .forget }
            }
        } message: {
            Text("This removes screen and voice pairing. To revoke control, also remove the Mac in Developer Mode.")
        }
    }

    private func move(_ step: SetupStep?) {
        if step == nil && entry != .settings {
            if call.config != nil { position = 0 }
            dismiss()
            return
        }
        if let step, entry == .start && call.config == nil { position = step.id }
        if step == nil { focus = nil }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) { guide = step }
    }

    private var settings: some View {
        List {
            if !call.active {
                Section {
                    if let config = call.config {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(config.name).font(.headline)
                                Text(config.hasTailscale ? "Wi-Fi and remote access" : "Same Wi-Fi")
                                    .font(.footnote).foregroundStyle(DiveInk.muted)
                            }
                        } icon: { Image(systemName: "laptopcomputer") }
                            .padding(.vertical, 5)
                        Button(action: call.checkConnection) {
                            HStack {
                                Label {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Check connection")
                                        if !call.reachability.isEmpty {
                                            Text(call.reachability)
                                                .font(.footnote).foregroundStyle(DiveInk.muted)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                } icon: { Image(systemName: "network") }
                                Spacer(minLength: 0)
                                if call.checking { ProgressView().controlSize(.small) }
                            }
                        }
                        .disabled(call.checking)
                        .accessibilityHint("Tests your Mac without sharing your screen or microphone.")
                    }
                    Button(action: beginScanner) {
                        Label(call.config == nil ? "Scan pairing code" : "Pair a different Mac", systemImage: "qrcode.viewfinder")
                    }
                    .disabled(requesting)
                }
                .listRowBackground(DiveInk.panel)
            }
            Section {
                Toggle(isOn: $glow) { Label("Voice glow", systemImage: "waveform.path") }
                if call.alertsDenied {
                    Button(action: appSettings) {
                        HStack {
                            Label("Allow notifications in Settings", systemImage: "bell.slash")
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.footnote.bold())
                        }
                    }
                } else {
                    Toggle(isOn: Binding(get: { call.answerAlerts }, set: call.setAnswerAlerts)) {
                        Label("Answer notifications", systemImage: "bell")
                    }
                }
            } footer: {
                Text("Answers may appear on your Lock Screen.")
                    .foregroundStyle(DiveInk.muted)
            }
            .listRowBackground(DiveInk.panel)

            if call.isSharing {
                Section {
                    Button {
                        call.end()
                        dismiss()
                    } label: {
                        Label("End session", systemImage: "xmark.circle")
                    }
                }
                .listRowBackground(DiveInk.panel)
            } else {
                Section {
                    Button { move(.network) } label: {
                        guideRow("Full setup guide", symbol: "book")
                    }
                    .accessibilityIdentifier("settings.setup")
                    .accessibilityHint("Revisit any step without changing your pairing.")
                    ShareLink(item: macDownloadURL) {
                        Label("Share Mac download link", systemImage: "square.and.arrow.up")
                    }
                    quickGuide(.shortcut)
                    quickGuide(.remote)
                }
                .listRowBackground(DiveInk.panel)

                Section("Privacy and control") {
                    DisclosureGroup("What Skydive can see") {
                        Text("Your Mac receives your voice and entire screen, including notifications. Skydive uses its online service and can see and control both devices. Stop sharing before opening private content.")
                            .foregroundStyle(DiveInk.muted).font(.subheadline).padding(.vertical, 6)
                    }
                    DisclosureGroup("How to stop") {
                        Text("Tap × at the bottom right or use the sharing indicator at the top of the screen. To revoke control, remove your Mac in Settings → Privacy & Security → Developer Mode.")
                            .foregroundStyle(DiveInk.muted).font(.subheadline).padding(.vertical, 6)
                    }
                    Button(action: appSettings) {
                        Label("iPhone app settings", systemImage: "arrow.up.right.square")
                    }
                    if call.config != nil {
                        Button("Forget this Mac", role: .destructive) { forget = true }
                            .foregroundStyle(DiveInk.muted)
                    }
                }
                .listRowBackground(DiveInk.panel)
            }
        }
        .scrollContentBackground(.hidden)
        .listSectionSpacing(20)
        .foregroundStyle(DiveInk.pearl)
        .labelStyle(SettingsLabel())
    }

    private func guideRow(_ title: String, symbol: String) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.bold())
                .foregroundStyle(DiveInk.muted).accessibilityHidden(true)
        }
    }

    private func quickGuide(_ step: SetupStep) -> some View {
        Button {
            focus = step
            move(step)
        } label: {
            guideRow(step.title, symbol: step.symbol)
        }
    }

    private func appSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private enum ScanIssue: String {
        case camera = "Allow camera access for Mobile Dive in Settings to scan your Mac’s pairing code."
        case unsupported = "Camera scanning is unavailable on this iPhone."
        case busy = "The camera is busy. Close other camera apps, then try again."
        case code = "Use the QR code shown in Mobile Dive on your Mac."
        case save = "Couldn’t save the pairing. Unlock your iPhone and try again."
        case forget = "Couldn’t forget this Mac. Unlock your iPhone and try again."
    }

    private func beginScanner() {
        guard !requesting else { return }
        requesting = true
        Task { @MainActor in
            guard DataScannerViewController.isSupported else {
                issue = .unsupported; requesting = false; return
            }
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                issue = .camera; requesting = false; return
            }
            guard DataScannerViewController.isAvailable else {
                issue = .busy; requesting = false; return
            }
            scanner = true
        }
    }

    private func handleScan() {
        guard requesting else { return }
        requesting = false
        if let scanned { proposed = scanned } else { issue = .code }
        scanned = nil
    }

    private func pair(_ config: LiveConfig) {
        do {
            try call.pair(config)
            position = 0
            if guide == .pair { move(.mac) } else { dismiss() }
        } catch { issue = .save }
    }
}

private struct SettingsLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.icon
                .foregroundStyle(DiveInk.flare)
                .frame(width: 24)
                .accessibilityHidden(true)
            configuration.title
        }
    }
}

private struct ScannerScreen: View {
    let scanned: (String?) -> Void
    let cancel: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    RoundedRectangle(cornerRadius: 34)
                        .fill(DiveInk.panel)
                        .aspectRatio(1, contentMode: .fit)
                        .overlay { PairScanner(selected: scanned) }
                        .clipShape(RoundedRectangle(cornerRadius: 34))
                        .overlay {
                            RoundedRectangle(cornerRadius: 34)
                                .strokeBorder(DiveInk.flare, lineWidth: 4)
                                .mask { VStack { corners; Spacer(); corners } }
                                .allowsHitTesting(false)
                        }
                        .shadow(color: DiveInk.ocean.opacity(0.14), radius: 30)
                    Text("Center the QR code from Mobile Dive on your own Mac.")
                        .font(.body).lineSpacing(2).multilineTextAlignment(.center)
                        .frame(maxWidth: 280).foregroundStyle(DiveInk.muted)
                }
                .padding(.horizontal, 30).padding(.vertical, 24)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .background(DiveInk.base.ignoresSafeArea())
            .navigationTitle("Scan pairing code").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
            }
        }
        .preferredColorScheme(.dark).fontDesign(.rounded).tint(DiveInk.flare)
    }

    private var corners: some View {
        HStack {
            Rectangle().frame(width: 56, height: 56)
            Spacer()
            Rectangle().frame(width: 56, height: 56)
        }
    }
}

private struct GuidePage: View {
    let step: SetupStep
    let pages: [SetupStep]
    let macName: String?
    let hasRemote: Bool
    let reviewing: Bool
    let move: (SetupStep?) -> Void
    let scan: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var index: Int { pages.firstIndex(of: step) ?? 0 }
    private var next: SetupStep? { pages.indices.contains(index + 1) ? pages[index + 1] : nil }
    private var needsPairing: Bool { step == .pair && macName == nil && !reviewing }

    var body: some View {
        VStack(spacing: 0) {
            if pages.count > 1 { progress }
            ScrollView {
                VStack(spacing: 0) {
                    GuideDrawing(step: step)
                        .padding(.bottom, 30)
                    Text(step.title)
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("setup.step.\(step.id)")
                    Text(step.prompt).font(.body).lineSpacing(3)
                        .foregroundStyle(DiveInk.muted)
                        .frame(maxWidth: 340).padding(.top, 12)
                    if step == .network {
                        MacLink().padding(.top, 20)
                    } else if step == .pair, let macName {
                        status("Paired with \(macName)")
                    } else if step == .remote && hasRemote {
                        status("Remote access configured")
                    }
                    NavigationLink {
                        GuideDetails(step: step)
                    } label: {
                        HStack(spacing: 6) {
                            Text(step.help)
                            Image(systemName: "chevron.right").font(.caption2.bold())
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DiveInk.flare)
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("setup.details")
                    .padding(.top, 8)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24).padding(.vertical, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.center, for: .alignment)
            .clipped()
            .id(step)
            .transition(reduceMotion ? .identity : .opacity)
            actions
        }
        .foregroundStyle(DiveInk.pearl)
        .sensoryFeedback(.selection, trigger: step)
    }

    private var progress: some View {
        Menu {
            ForEach(pages) { item in
                Button { move(item) } label: {
                    Label(item.title, systemImage: item == step ? "checkmark" : item.symbol)
                }
                .disabled(!reviewing && macName == nil && item.id > SetupStep.pair.id)
            }
        } label: {
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    ForEach(pages) { item in
                        Capsule().fill(item.id <= step.id ? DiveInk.flare : .white.opacity(0.14))
                            .frame(height: 4)
                    }
                }
                HStack(spacing: 5) {
                    Text("\(index + 1) of \(pages.count)").monospacedDigit()
                    Image(systemName: "chevron.down").font(.caption2.bold())
                }
                .font(.footnote.weight(.medium)).fixedSize()
            }
            .frame(minHeight: 44).padding(.horizontal, 25)
        }
        .accessibilityLabel("Step \(index + 1) of \(pages.count)")
        .accessibilityHint("Choose a setup step")
    }

    private func status(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(.subheadline.weight(.medium)).foregroundStyle(DiveInk.flare)
            .padding(.top, 18)
    }

    private var actions: some View {
        VStack(spacing: 6) {
            if step == .remote || (step == .pair && !needsPairing) {
                Button(action: scan) {
                    Label("Scan pairing code", systemImage: "qrcode.viewfinder")
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                }
                .foregroundStyle(DiveInk.flare)
            }
            HStack(spacing: 12) {
                if index > 0 {
                    Button { move(pages[index-1]) } label: {
                        Image(systemName: "arrow.left").font(.headline)
                            .frame(width: 58, height: 58)
                            .background(DiveInk.panel, in: Circle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Previous step")
                }
                Button {
                    if needsPairing { scan() } else { move(next) }
                } label: {
                    if needsPairing {
                        Label("Scan pairing code", systemImage: "qrcode.viewfinder")
                    } else {
                        Text(next != nil ? "Continue" : reviewing ? "Back to Settings" : "Finish setup")
                    }
                }
                .buttonStyle(DiveButton())
            }
        }
        .padding(.horizontal, 25).padding(.top, 8).padding(.bottom, 17)
    }
}

private let macDownloadURL = URL(string: "https://mobile-dive.web.app/download#mac")!

private struct MacLink: View {
    @State private var copied = false
    @Environment(\.dynamicTypeSize) private var size
    private let download = macDownloadURL

    var body: some View {
        let layout = size >= .xxLarge ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            Link("mobile-dive.web.app/download", destination: download)
                .font(.footnote.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
            HStack(spacing: 0) {
                Button {
                    UIPasteboard.general.url = download
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(copied ? "Link copied" : "Copy Mac download link")
                .sensoryFeedback(.success, trigger: copied)
                ShareLink(item: download) {
                    Image(systemName: "square.and.arrow.up")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Share Mac download link")
            }
        }
        .foregroundStyle(DiveInk.flare)
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(DiveInk.panel, in: RoundedRectangle(cornerRadius: 18))
    }
}

// The main page names one task. Longer instructions are shared with the Mac
// and available on demand without changing a pairing or requesting access.
private extension SetupStep {
    var prompt: LocalizedStringKey {
        switch self {
        case .network: "Send this link to your Mac. Move **Mobile Dive** to Applications and open it. Keep both devices on the same Wi-Fi."
        case .developer: "On iPhone, go to **Settings → Privacy & Security → Developer Mode**. If it’s off, turn it on, restart and confirm."
        case .control: "Choose **Pair iPhone** on your Mac. In **Developer Mode**, select **Mobile Dive** and enter the code from your Mac."
        case .pair: "Choose **Pair iPhone** in Mobile Dive on your Mac. Scan the private QR code and confirm your Mac’s name."
        case .mac: "Follow the prompts on your Mac until you see **Ready for voice**. Finish any calls first. The microphone installer restarts audio."
        case .share: "Close the Mac viewer. When you start a session, turn on **Microphone** and tap **Share Entire Screen**. Your Mac sees notifications too."
        case .tryIt: "Once you see **Listening**, tap **+** and say “Tap plus twice.”"
        case .shortcut: "In **Settings → Action Button → Shortcut**, choose **Toggle Mobile Dive**. Hold the button to start or stop."
        case .remote: "On the same Wi-Fi, connect both devices to Tailscale. Enable remote access in your Mac’s **Setup guide** and scan the new code here."
        }
    }

    var help: String {
        switch self {
        case .network: "Check requirements"
        case .developer: "Can’t find it?"
        case .control: "How to pair"
        case .pair: "Where’s the code?"
        case .mac: "Mac permissions"
        case .share: "What gets shared?"
        case .tryIt: "More commands"
        case .shortcut: "How it works"
        case .remote: "Before you leave"
        }
    }
}

private struct GuideDetails: View {
    let step: SetupStep

    private var instructions: [String] {
        guard step == .network else { return step.instructions }
        return [
            "Use an iPhone with iOS 27 or later and a Mac with Apple silicon, macOS 26 or later and Skydive in ChatGPT.",
            "Install Mobile Dive on your Mac. Unlock both devices on the same Wi-Fi and allow Local Network access."
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 23) {
                ForEach(Array(instructions.enumerated()), id: \.offset) { index, instruction in
                    HStack(alignment: .top, spacing: 14) {
                        Text("\(index + 1)").font(.subheadline.bold())
                            .foregroundStyle(DiveInk.flare)
                            .padding(.horizontal, 5).frame(minWidth: 28, minHeight: 28)
                            .background(DiveInk.flare.opacity(0.12), in: Circle())
                        Text(instruction)
                            .font(.body).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 3)
                    }
                    .accessibilityElement(children: .combine)
                }
                if step == .network { MacLink() }
                if step == .share {
                    Text("Skydive uses its online service and can see and control both devices. Stop sharing before opening private content.")
                        .font(.subheadline).lineSpacing(2).foregroundStyle(DiveInk.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .navigationTitle(step.title)
        .navigationBarTitleDisplayMode(.inline)
        .foregroundStyle(DiveInk.pearl)
        .background(DiveInk.base.ignoresSafeArea())
    }
}
