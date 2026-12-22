import SwiftUI
import UIKit

/// Each screen follows a real setup milestone. Only the owner can approve
/// pairing, the local VPN, installation or account access.
struct FlightGuide: View {
    @ObservedObject var model: FlightLive
    @ObservedObject var device: FlightModel
    let finish: () -> Void
    let test: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.scenePhase) private var scene
    @State private var showingDetails = false
    @State private var recheck = false
    private var busy: Bool { device.pairing || device.busy || model.phase != .idle || model.signingIn }
    private var repair: Bool { model.needsPairing || device.repairSuggested }
    /// The latest failure from pairing, the tap test or the connection check.
    private var fault: FlightFault? { busy ? nil : device.fault ?? model.fault }
    private var report: String { device.fault != nil ? device.report : model.report }
    private var error: Bool { fault != nil }
    private var offer: Bool { model.supportStep == .offer && !busy && !error }
    private var verified: Bool { !repair && model.readyForLogin && !busy && !error }
    private var complete: Bool { verified && model.signedIn }
    private var step: Int { !device.paired || device.pairing || repair ? 1 : (verified ? 3 : 2) }
    private var title: String {
        if device.pairing || device.busy { return device.title }
        if let fault { return fault.title }
        if repair && !busy { return "Pair this iPhone again" }
        if model.signingIn { return "Finish signing in" }
        if let t = model.supportStep.title { return t }
        if model.phase == .stopping { return model.status.isEmpty ? "Finishing up" : "Checking controls" }
        if model.phase != .idle { return "Checking controls" }
        if !device.paired { return device.title.isEmpty ? "Your iPhone, by voice" : device.title }
        if verified { return "Controls verified" }
        return "Check this iPhone"
    }
    private var subtitle: String {
        if device.pairing || device.busy { return device.info }
        if let fault { return fault.message }
        if repair && !busy {
            return
                "iOS didn’t accept the saved pairing. Pair again on Wi-Fi. Your ChatGPT sign-in stays in place."
        }
        if model.signingIn { return "Return here after approving in Safari." }
        if offer { return "One small download lets Skydive tap, type and switch apps." }
        if busy { return model.status.isEmpty ? "Keep Mobile Dive open." : model.status }
        if !device.paired {
            return device.info.isEmpty
                ? "Ask Skydive to open apps, tap and type. Pair this iPhone on Wi-Fi to get started."
                : device.info
        }
        if complete {
            return "Try a tap here, or finish setup and start talking to Skydive."
        }
        if verified { return "Connect your ChatGPT account to use Skydive. You choose when to share." }
        return "You’re paired. Let’s make sure Skydive can control your iPhone."
    }
    private var note: String {
        if busy { return "" }
        if fault != nil { return "" }
        if repair { return "Approve Mobile Dive in Settings → Privacy & Security → Developer Mode." }
        let files = "If iOS needs Apple’s control files, Mobile Dive downloads 20.5 MB and sends Apple device details to approve them."
        if !device.paired { return "Allow Local Network. Pairing stays on your iPhone. " + files }
        if offer { return "20.5 MB from GitHub or jsDelivr. Apple receives device details to approve setup." }
        if verified && !model.signedIn {
            return "Independent app. Experimental sign-in opens in Safari and may be labeled Codex."
        }
        if complete { return "You’ll approve the mic and screen before each call." }
        return "The local VPN may disconnect another VPN. No microphone or screen sharing during setup. " + files
    }
    var body: some View {
        GeometryReader { bounds in
            let tight = bounds.size.height < 660 || type.isAccessibilitySize
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 0) {
                        FlightCloud(
                            symbol: error ? "exclamationmark" : verified ? "checkmark" : nil,
                            moving: busy, paused: showingDetails || scene != .active
                        )
                        .frame(height: error ? (tight ? 72 : 104) : tight ? 116 : (device.pairing ? 148 : min(190, bounds.size.height * 0.29)))
                        .padding(.bottom, error ? 16 : tight ? 22 : 38)
                        if !model.supportStep.busy {
                            HStack(spacing: 9) {
                                ForEach(1...3, id: \.self) { index in
                                    Capsule().fill(
                                        index <= step ? FlightPalette.action : FlightPalette.ink.opacity(0.13)
                                    )
                                    .frame(width: index == step ? 23 : 6, height: 6)
                                }
                            }.accessibilityElement().accessibilityLabel("Step \(step) of 3")
                        }
                        Text(title).font(.system(.title, design: .default, weight: .bold))
                            .tracking(-0.8).multilineTextAlignment(.center)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader).padding(.top, 20)
                            .padding(.horizontal, 18)
                        if let progress = model.supportStep.progress {
                            let value = model.checked ? 1 : progress
                            ProgressView(value: value)
                                .progressViewStyle(SetupTrack())
                                .accessibilityLabel("Setup progress")
                                .accessibilityIdentifier("flight.preparation.progress")
                                .frame(maxWidth: 230).padding(.horizontal, 28).padding(.top, 24)
                                .animation(reduced ? nil : .easeOut(duration: 0.23), value: value)
                        } else {
                            Text(subtitle).font(.body).foregroundStyle(FlightPalette.detail)
                                .lineSpacing(3).frame(maxWidth: 360).fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 30).padding(.top, 12)
                            if let fault {
                                FaultSteps(fault: fault).padding(.horizontal, 22).padding(.top, 20)
                            }
                            if device.pairing {
                                Text(
                                    "If iOS needs a restart, confirm Developer Mode after unlocking, then pair again."
                                )
                                .foregroundStyle(FlightPalette.detail).font(.subheadline).padding(.horizontal, 32)
                                .padding(.top, 18)
                            } else if busy {
                                ProgressView().tint(FlightPalette.action).padding(.top, 20)
                            }
                        }
                        if type.isAccessibilitySize { footer.padding(.top, 16) }
                    }
                    .padding(.vertical, 12).frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.center, for: .alignment).scrollBounceBehavior(.basedOnSize)
                .id(step.description + title)
                VStack(spacing: 12) {
                    if let fault {
                        HStack(spacing: 28) {
                            FaultDetailsButton(fault: fault, report: report)
                            if fault.fix == .appSettings {
                                Button("Try again") { device.paired ? check() : device.pair() }
                                    .font(.body.weight(.medium)).frame(minHeight: 44)
                                    .accessibilityIdentifier("flight.recheck")
                            } else if device.paired && fault.fix != .retry && fault.fix != .prepare {
                                Button("Check again", action: check)
                                    .font(.body.weight(.medium)).frame(minHeight: 44)
                                    .accessibilityIdentifier("flight.recheck")
                            }
                        }
                    } else if repair && !busy {
                        Button("Check again", action: check)
                            .frame(minHeight: 44).accessibilityIdentifier("flight.recheck")
                    } else if verified {
                        Button("Test one tap", action: test).accessibilityIdentifier("flight.guide.tap")
                            .font(.body.weight(.medium)).frame(minHeight: 44)
                    } else if offer {
                        Button("Setup details") { showingDetails = true }
                            .font(.body.weight(.medium)).frame(minHeight: 44)
                            .accessibilityIdentifier("flight.details")
                    }
                    mainButton
                    if !type.isAccessibilitySize { footer }
                }
                .frame(maxWidth: 370).padding(.horizontal, 22).padding(.top, 6).padding(.bottom, 16)
            }
            .animation(reduced ? nil : .easeInOut(duration: 0.36), value: step)
            .animation(reduced ? nil : .easeInOut(duration: 0.25), value: offer)
        }
        .multilineTextAlignment(.center)
        .sheet(
            isPresented: $showingDetails,
            onDismiss: {
                defer { recheck = false }
                if recheck && offer && scene == .active { model.checkConnection() }
            }
        ) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        info(
                            "iphone",
                            "Apple’s Developer Disk Image adds the controls Skydive needs. Use it only if you’re authorized to use Apple’s developer tools."
                        )
                        info(
                            "arrow.down.circle",
                            "Mobile Dive downloads 20.5 MB over Wi-Fi from doronz88’s DeveloperDiskImage mirror on GitHub, or its copy on jsDelivr, and checks every file against Xcode 27C47. It downloads before starting the local VPN, so your own VPN stays on until then."
                        )
                        info(
                            "lock.shield",
                            "For signing, Mobile Dive sends device identifiers directly to Apple. Your screen and microphone stay private during setup."
                        )
                        Button("Check again") {
                            recheck = true
                            showingDetails = false
                        }
                        .accessibilityIdentifier("flight.recheck")
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }.padding(24)
                }
                .navigationTitle("Setup details").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingDetails = false }.accessibilityIdentifier("flight.details.done")
                    }
                }
            }
            .presentationDetents(type.isAccessibilitySize ? [.large] : [.fraction(0.62), .large])
            .presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder private var footer: some View {
        if !note.isEmpty {
            Text(note).font(.footnote).foregroundStyle(FlightPalette.detail)
                .lineSpacing(2).padding(.horizontal, 10).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func info(_ symbol: String, _ copy: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.body.weight(.medium)).foregroundStyle(FlightPalette.action)
                .accessibilityHidden(true).frame(width: 22)
            Text(copy).font(.subheadline).foregroundStyle(FlightPalette.detail)
                .lineSpacing(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
    }
    @ViewBuilder private var mainButton: some View {
        if busy {
            if model.supportStep == .installing || model.phase == .stopping {
                Color.clear.frame(height: 56).accessibilityHidden(true)
            } else if model.supportStep.busy {
                Button(action: model.stop) {
                    Text("Cancel").font(.body.weight(.medium))
                        .foregroundStyle(FlightPalette.action)
                        .frame(minWidth: 110, minHeight: 56).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("flight.stop")
            } else {
                button("Cancel", "stop", secondary: true) {
                    if device.pairing || device.busy {
                        device.stop()
                    } else if model.signingIn {
                        model.cancelSignIn()
                    } else {
                        model.stop()
                    }
                }
            }
        } else if let fault, fault.fix != .none {
            switch fault.fix {
            case .pair: button("Pair again", "repair", action: device.pair)
            case .appSettings: button("Open Settings", "settings.open", action: AppSettings.open)
            case .signIn: button("Connect ChatGPT", "connect", action: model.signIn)
            case .prepare where model.supportStep == .offer:
                button("Try again", "prepare", action: model.prepareControls)
            default:
                if device.paired { button("Try again", "verify", action: check) }
                else { button("Pair this iPhone", "pair", action: device.pair) }
            }
        } else if repair {
            button("Pair again", "repair", action: device.pair)
        } else if !device.paired {
            button("Pair this iPhone", "pair", action: device.pair)
        } else if offer {
            button("Download and install", "prepare", action: model.prepareControls)
        } else if !verified {
            button("Check controls", "verify", action: check)
        } else if !model.signedIn {
            button("Connect ChatGPT", "connect", action: model.signIn)
        } else {
            button("Finish setup", "finish", action: finish)
        }
    }
    private func check() {
        device.repairSuggested = false
        device.dismissFault()
        model.checkConnection()
    }
    private func button(_ label: String, _ id: String, secondary: Bool = false, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(label).font(.headline)
                if !secondary { Image(systemName: "arrow.right").font(.callout.bold()).accessibilityHidden(true) }
            }
        }.buttonStyle(FlightButton(secondary ? .quiet : .primary))
            .accessibilityIdentifier("flight." + id)
    }
}

/// Keep a single native progress element. The track itself is decoration.
private struct SetupTrack: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        let fraction = configuration.fractionCompleted ?? 0
        Capsule().fill(FlightPalette.ink.opacity(0.09))
            .overlay(alignment: .leading) {
                GeometryReader { track in
                    Capsule().fill(
                        LinearGradient(
                            colors: [FlightPalette.action, Color(red: 0.09, green: 0.71, blue: 0.82)],
                            startPoint: .leading, endPoint: .trailing)
                    )
                    .frame(width: track.size.width * fraction)
                }
            }
            .frame(height: 7)
    }
}
