import SwiftUI

@main struct FlightApp: App {
    @StateObject private var check = FlightModel()
    @StateObject private var live = FlightLive()
    @ViewBuilder private var root: some View {
        #if DEBUG
        if let kind = SelfCheck.requested { SelfCheckView(kind: kind, model: check, live: live) }
        else { LiveView(model: live, setup: check) }
        #else
        LiveView(model: live, setup: check)
        #endif
    }
    var body: some Scene {
        WindowGroup {
            root
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) {
                    _ in live.foreground()
                }
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: UIApplication.protectedDataWillBecomeUnavailableNotification)
                ) { _ in
                    check.stop()
                    live.locked()
                }
        }
    }
}

private struct TouchPad: UIViewRepresentable {
    let model: FlightModel
    func makeUIView(context: Context) -> FlightTarget {
        let view = FlightTarget()
        view.backgroundColor = .clear
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Local touch target"
        view.accessibilityTraits = .image
        view.model = model
        model.target = view
        return view
    }
    func updateUIView(_ view: FlightTarget, context: Context) {
        model.target = view
        view.accessibilityValue = model.hit ? "Touch received" : "Waiting"
    }
}

struct FlightView: View {
    @ObservedObject var model: FlightModel
    @State private var confirm = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    private var fault: FlightFault? { model.busy || model.pairing ? nil : model.fault }
    private var action: some View {
        Button(
            model.repairSuggested || model.fault?.fix == .pair
                ? "Pair again" : model.paired ? "Test one tap" : "Pair this iPhone"
        ) {
            if model.paired && !model.repairSuggested && model.fault?.fix != .pair { model.test() } else { model.pair() }
        }.buttonStyle(FlightButton())
    }
    var body: some View {
        GeometryReader { space in
            let diameter = max(92, min(166, space.size.height * (type.isAccessibilitySize ? 0.16 : 0.235)))
            let available = max(0, (space.size.height - diameter) / 2 - 8)
            VStack(spacing: 8) {
                ScrollView {
                    VStack(spacing: 12) {
                        Text(
                            model.title.isEmpty
                                ? (model.paired ? "Ready for a tap" : "Pair this iPhone") : model.title
                        )
                        .font(.title.bold()).tracking(-0.75)
                        .accessibilityAddTraits(.isHeader)
                        Text(
                            model.info.isEmpty
                                ? (model.paired
                                    ? "Keep your hands off the blue target. Mobile Dive will tap it for you."
                                    : "Pair this iPhone to try one tap here.") : model.info
                        )
                        .font(.body).foregroundStyle(FlightPalette.detail).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: 350).frame(maxWidth: .infinity).padding(.vertical, 10)
                }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.center, for: .alignment)
                .frame(height: available)
                // All animation is below the target. Its bounds must be identical
                // between issuing the tap and receiving the UIKit event.
                ZStack {
                    Circle().fill(.white.opacity(0.69))
                        .overlay(Circle().stroke(.white, lineWidth: 1.5))
                    Circle().fill(
                        LinearGradient(
                            colors: model.hit
                                ? [Color(red: 0.0, green: 0.75, blue: 0.67), FlightPalette.sea]
                                : [Color(red: 0.12, green: 0.67, blue: 1), FlightPalette.action],
                            startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    .shadow(color: FlightPalette.action.opacity(0.24), radius: 14, y: 7)
                    .padding(model.armed ? 9 : 16)
                    Image(systemName: model.hit ? "checkmark" : "hand.tap")
                        .font(.system(size: diameter * 0.31, weight: .medium))
                        .foregroundStyle(.white)
                }
                .animation(reduced ? nil : .smooth(duration: 0.24), value: model.hit)
                .allowsHitTesting(false).accessibilityHidden(true).frame(width: diameter, height: diameter)
                .overlay { TouchPad(model: model) }
                // On a short screen the steps scroll and the button stays put.
                VStack(spacing: 10) {
                    ScrollView {
                        VStack(spacing: 14) {
                            if let fault {
                                FaultSteps(fault: fault)
                                FaultDetailsButton(fault: fault, report: model.report)
                            } else if model.busy || model.pairing {
                                ProgressView()
                                Button("Cancel", action: model.stop).buttonStyle(FlightButton(.quiet))
                            } else {
                                action
                                Text(
                                    model.paired
                                        ? "Stay on trusted Wi-Fi. This test uses a local VPN and may disconnect another VPN."
                                        : "Approve in iOS Settings. The pairing stays on this iPhone."
                                )
                                .font(.footnote).foregroundStyle(FlightPalette.detail).lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }.padding(.top, fault == nil ? 16 : 8).padding(.bottom, fault == nil ? 16 : 0)
                            .frame(maxWidth: 370).frame(maxWidth: .infinity)
                    }.scrollBounceBehavior(.basedOnSize)
                        .defaultScrollAnchor(.bottom, for: .alignment)
                        .id(fault?.code)
                    if fault != nil { action.frame(maxWidth: 370).padding(.bottom, 16) }
                }
                .frame(height: available)
            }
            .padding(.horizontal, 22)
            .frame(width: space.size.width, height: space.size.height)
        }
        .multilineTextAlignment(.center).foregroundStyle(FlightPalette.ink)
        .background { FlightSky() }.tint(FlightPalette.action)
        .toolbar {
            if model.paired && !model.busy && !model.pairing {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Pair again", action: model.pair)
                        Button("Remove local setup", role: .destructive) { confirm = true }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("Pairing options")
                }
            }
        }
        .confirmationDialog("Remove local pairing and VPN?", isPresented: $confirm) {
            Button("Remove local setup", role: .destructive, action: model.forget)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            model.leaving()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            if model.busy { model.stop() }
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: UIApplication.protectedDataWillBecomeUnavailableNotification)
        ) { _ in model.stop() }
    }
}
