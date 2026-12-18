import SwiftUI

@main struct SkydiveLive: App {
    @StateObject private var call = Call.shared
    @Environment(\.scenePhase) var phase

    var body: some Scene {
        WindowGroup {
            FlightView(call: call)
                .onChange(of: phase, initial: true) {
                    if phase == .active { call.reload(); handleShortcut() }
                }
                .onChange(of: call.shortcutPending) { handleShortcut() }
        }
    }

    private func handleShortcut() {
        guard phase == .active, call.shortcutPending else { return }
        call.shortcutPending = false
        if !call.active && call.settings { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            if UIApplication.shared.applicationState == .active { call.toggle() }
        }
    }
}

struct DiveButton: ButtonStyle {
    var subdued = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded, weight: .bold))
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 60)
            .foregroundStyle(.white)
            .background {
                if subdued {
                    Capsule().fill(DiveInk.panel)
                } else {
                    Capsule().fill(LinearGradient(
                        colors: [Color(red: 0.13, green: 0.50, blue: 1),
                                 Color(red: 0.06, green: 0.34, blue: 0.94),
                                 Color(red: 0.10, green: 0.29, blue: 0.92)],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }
            .overlay(Capsule().strokeBorder(
                LinearGradient(colors: [.white.opacity(subdued ? 0.16 : 0.43),
                                        .white.opacity(0.07), DiveInk.flare.opacity(0.24)],
                               startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .shadow(color: subdued ? .clear : DiveInk.ocean.opacity(0.23), radius: 22, y: 7)
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.54)
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.971 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.19), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

private extension View {
    func panel() -> some View {
        background(DiveInk.panel, in: RoundedRectangle(cornerRadius: 26))
            .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(.white.opacity(0.09), lineWidth: 1))
    }
}

struct FlightView: View {
    @ObservedObject var call: Call
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var entry: SetupEntry = .settings
    @State private var answerOpen = false
    @State private var infoOpen = false
    @State private var practice = false
    @State private var bounce = false
    @AppStorage("voice.glow") private var glow = true

    private var welcome: Bool { call.config == nil && !call.active }
    private var live: Bool { call.step == .live }
    private var covered: Bool { call.settings || answerOpen || infoOpen }
    private var interrupted: Bool { !call.active && !call.note.isEmpty }
    private var animation: Animation? { reduceMotion ? nil : .smooth(duration: 0.36) }
    private var visibleAnswer: String? { !call.active || call.isSharing ? call.answer : nil }

    var body: some View {
        GeometryReader { box in
            let compact = visibleAnswer != nil || interrupted
            let diameter: CGFloat = typeSize.isAccessibilitySize || compact ? 80 : welcome ? 164 : 116
            VStack(spacing: 0) {
                header.dynamicTypeSize(...DynamicTypeSize.xxxLarge).padding(.horizontal, 17).padding(.top, 6)
                ScrollView {
                    VStack(spacing: 0) {
                        if live {
                            conversation.font(.title2).foregroundStyle(.white.opacity(0.92))
                        } else {
                            Button {
                                call.resetError()
                                if !reduceMotion { bounce.toggle() }
                            } label: {
                                VoiceOrb(level: 0, live: false, paused: covered, interrupted: interrupted)
                                    .frame(width: diameter, height: diameter)
                                    .contentShape(Circle())
                            }
                                .buttonStyle(.plain)
                                .disabled(call.active)
                                .accessibilityLabel("Dismiss error")
                                .accessibilityIdentifier("session.reset")
                                .accessibilityHidden(!interrupted)
                                .sensoryFeedback(.impact(weight: .light), trigger: bounce)
                                .keyframeAnimator(initialValue: 0.0, trigger: bounce) { orb, jump in
                                    orb.scaleEffect(x: 1 - jump * 0.043, y: 1 + jump * 0.055)
                                        .offset(y: -jump * diameter * 0.055)
                                } keyframes: { _ in
                                    CubicKeyframe(-0.48, duration: 0.09)
                                    CubicKeyframe(1, duration: 0.21)
                                    SpringKeyframe(0, duration: 0.43, spring: .bouncy)
                                }
                                .padding(.bottom, compact ? 5 : 12)
                            status
                            if let answer = visibleAnswer {
                                AnswerPreview(answer: answer, expand: { answerOpen = true }, clear: call.clearAnswer)
                                    .padding(.horizontal, 23).padding(.top, 20).transition(.opacity)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10).padding(.bottom, live ? 10 : 26)
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0), .init(color: .black, location: 0.035),
                        .init(color: .black, location: 0.967), .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .scrollBounceBehavior(.basedOnSize)
                if live {
                    sessionControls
                } else {
                    controls.padding(.horizontal, 26).padding(.bottom, 8).padding(.top, 8)
                }
            }
            .animation(animation, value: call.step)
            .animation(animation, value: visibleAnswer != nil)
            .animation(animation, value: practice)
            .animation(animation, value: interrupted)
        }
        .foregroundStyle(DiveInk.pearl)
        .background(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                Color(white: 0.07)
                if live && glow && !call.reconnecting {
                    VoiceEdge(level: call.level, paused: covered)
                        .transition(.opacity)
                }
            }
            .ignoresSafeArea()
            .animation(animation, value: live)
        }
        .tint(DiveInk.flare)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $call.settings, onDismiss: { entry = .settings }) { [entry] in
            SetupSheet(call: call, entry: entry)
        }
        .sheet(isPresented: $answerOpen) { AnswerSheet(call: call) }
        .sheet(isPresented: $infoOpen) { SharingInfo(call: call) }
        .onChange(of: call.answer) {
            if call.answer == nil { answerOpen = false } else { practice = false }
        }
        .onChange(of: call.active) {
            practice = false
            infoOpen = false
            if !call.active { call.settings = false }
        }
    }

    private func open(_ destination: SetupEntry) {
        entry = destination
        call.settings = true
    }

    private var header: some View {
        VStack(spacing: 15) {
            HStack(spacing: 4) {
                Button { open(.settings) } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 46, height: 46).contentShape(Circle())
                }
                .buttonStyle(.plain).glassEffect().disabled(call.active && !live)
                .accessibilityLabel("Settings")
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    if live {
                        VoiceOrb(level: call.level, live: !call.reconnecting, paused: covered || call.reconnecting)
                            .frame(width: 26, height: 26)
                    }
                    Text("Mobile Dive")
                        .font(.headline).lineLimit(1).minimumScaleFactor(0.85)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
                if live {
                    Button { practice.toggle() } label: {
                        Image(systemName: practice ? "minus" : "plus")
                            .font(.system(size: 19, weight: .medium))
                            .frame(width: 46, height: 46).contentShape(Circle())
                    }
                    .buttonStyle(.plain).glassEffect()
                    .accessibilityLabel(practice ? "Hide practice" : "Try a command")
                    .accessibilityIdentifier("practice.toggle")
                    .disabled(call.reconnecting)
                } else if !welcome {
                    Button { infoOpen = true } label: {
                        Image(systemName: "info.circle").font(.system(size: 19))
                            .frame(width: 46, height: 46).contentShape(Circle())
                    }
                    .buttonStyle(.plain).glassEffect().disabled(call.active && !call.isSharing)
                    .accessibilityLabel("Screen & mic sharing").accessibilityIdentifier("sharing.info")
                } else {
                    Color.clear.frame(width: 46, height: 46)
                }
            }
            if let config = call.config {
                HStack(spacing: 7) {
                    Image(systemName: "laptopcomputer").accessibilityHidden(true)
                    Text(verbatim: config.name).lineLimit(1).truncationMode(.middle)
                    if call.isSharing {
                        Text("·")
                        Text(String(format: "%02d:%02d", call.seconds/60, call.seconds%60))
                            .fixedSize()
                    }
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.66))
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private var conversation: some View {
        if call.reconnecting {
            Text("Control paused").foregroundStyle(.secondary)
        } else if practice {
            PracticeCounter(call: call)
                .padding(.horizontal, 24)
        } else if let answer = call.answer {
            Button { answerOpen = true } label: {
                VStack(spacing: 14) {
                    Text(verbatim: answer).lineLimit(6).privacySensitive()
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 28).padding(.vertical, 14).contentShape(Rectangle())
            }
            .accessibilityHint("Read the full answer.")
            .buttonStyle(.plain)
        } else {
            Text(call.caption.isEmpty ? "Go ahead, I’m listening" : call.caption)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sessionControls: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                if call.reconnecting { ProgressView().controlSize(.small) }
                else { SoundMark(level: call.level) }
                Text(call.title).lineLimit(1).minimumScaleFactor(0.78)
                    .font(.subheadline.weight(.medium))
            }
            .foregroundStyle(.white.opacity(0.82))
            .padding(.horizontal, 14).frame(minHeight: 40)
            .background(.black.opacity(0.28), in: Capsule()).glassEffect(.clear, in: Capsule())
            Spacer(minLength: 2)
            Button { infoOpen = true } label: {
                Image(systemName: "info.circle").font(.system(size: 19))
                    .frame(width: 48, height: 48).contentShape(Circle())
                    .background(.black.opacity(0.28), in: Circle())
            }
            .buttonStyle(.plain).glassEffect(.clear, in: Circle())
            .accessibilityLabel("Sharing screen & mic").accessibilityIdentifier("sharing.info")
            Button { call.end() } label: {
                Image(systemName: "xmark").font(.system(size: 20, weight: .medium))
                    .frame(width: 48, height: 48).contentShape(Circle())
                    .background(.black.opacity(0.33), in: Circle())
            }
            .buttonStyle(.plain).glassEffect(.clear, in: Circle())
            .accessibilityLabel("End session").accessibilityIdentifier("session.toggle")
        }
        .padding(.horizontal, 22).padding(.vertical, 15)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var statusTitle: String {
        if welcome { return "Skydive on iPhone" }
        if interrupted { return call.failedBeforeSharing ? "Couldn’t start" : "Session interrupted" }
        return call.title
    }

    private var status: some View {
        VStack(spacing: 10) {
            Text(statusTitle)
                .font(welcome ? .title.bold() : .title2).tracking(-0.38)
                .contentTransition(.identity).accessibilityAddTraits(.isHeader)
            if interrupted {
                Text(call.note).foregroundStyle(DiveInk.muted)
                Button("Check setup") { open(.settings) }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(DiveInk.flare).frame(minHeight: 44)
            } else if welcome {
                Text("Use your voice to control your iPhone through your Mac.")
                    .frame(maxWidth: 275).foregroundStyle(DiveInk.muted)
            } else if !call.caption.isEmpty {
                Text(call.caption).foregroundStyle(DiveInk.muted)
            }
        }
        .frame(maxWidth: 375)
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 23)
    }

    private var controls: some View {
        VStack(spacing: 8) {
            Button {
                if welcome { open(.start) } else { call.toggle() }
            } label: {
                HStack(spacing: 9) {
                    if !welcome {
                        Image(systemName: call.active ? (call.isSharing ? "stop.fill" : "xmark") : "mic.fill")
                    }
                    Text(welcome ? "Get started" : call.active ? (call.isSharing ? "End session" : "Cancel")
                            : "Start Skydive")
                    if welcome { Image(systemName: "arrow.right") }
                }
            }
            .buttonStyle(DiveButton(subdued: call.active))
            .frame(maxWidth: welcome || typeSize.isAccessibilitySize ? .infinity : 216)
            .disabled(call.step == .stopping)
            .accessibilityIdentifier("session.toggle")
            if welcome {
                Button { open(.pair) } label: {
                    Label("Scan pairing code", systemImage: "qrcode.viewfinder")
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 46)
                }.buttonStyle(.plain)
            } else {
                Text(call.isSharing ? "Sharing screen & mic" : "Shares your screen and microphone")
                    .font(.footnote).foregroundStyle(.secondary).frame(minHeight: 36)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

private struct SoundMark: View {
    let level: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let gain = reduceMotion ? 0.42 : level
        HStack(spacing: 1.5) {
            ForEach(0..<5) { index in
                let height = [2.0, 7.0, 11.0, 6.0, 3.0][index]
                Capsule().frame(width: 1.65, height: 2.2 + height * (0.62 + gain * 0.89))
            }
        }
        .frame(width: 16, height: 20).accessibilityHidden(true)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: gain)
    }
}

private struct SharingInfo: View {
    @ObservedObject var call: Call
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let mac = call.config {
                        HStack {
                            Label(mac.name, systemImage: "laptopcomputer")
                            Spacer()
                            if call.isSharing, let latency = call.latency {
                                Text("\(latency) ms").monospacedDigit().foregroundStyle(DiveInk.flare)
                            }
                        }.font(.headline)
                    }
                    if !call.isSharing {
                        Text("Turn on Microphone and tap Share Entire Screen. Tap outside the panel to return.")
                    }
                    Text("Your Mac receives your voice and screen, including notifications. Skydive can see and control both devices.")
                    Text("Tap × at the bottom right or use the sharing indicator at the top of your screen.")
                }
                .font(.callout).lineSpacing(2).frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .navigationTitle("Screen & mic").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                if call.isSharing {
                    Button { call.end(); dismiss() } label: {
                        Label("End session", systemImage: "stop.fill")
                    }.buttonStyle(DiveButton()).padding(.horizontal, 22).padding(.vertical, 12)
                }
            }
            .background(DiveInk.base.ignoresSafeArea())
        }
        .fontDesign(.rounded).tint(DiveInk.flare).preferredColorScheme(.dark)
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}

private struct PracticeCounter: View {
    @ObservedObject var call: Call
    @State private var reachedTwo = false
    @State private var complete = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var prompt: String {
        if complete { return "Try “Open Calculator.”" }
        return reachedTwo ? "Say “Tap minus once.”" : "Say “Tap plus twice.”"
    }

    var body: some View {
        VStack(spacing: 13) {
            HStack(spacing: 6) {
                if complete {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(DiveInk.flare)
                }
                Text(prompt).font(.subheadline.weight(.medium)).foregroundStyle(DiveInk.pearl)
                    .multilineTextAlignment(.center)
            }
            HStack {
                key("minus", -1)
                Spacer()
                Text("\(call.counter)")
                    .font(.system(size: 38, weight: .semibold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText(value: Double(call.counter)))
                Spacer()
                key("plus", 1)
            }
        }
        .padding(.horizontal, 23).padding(.vertical, 17).panel()
        .onChange(of: call.counter) { _, n in
            if n == 2 { reachedTwo = true }
            if reachedTwo && n == 1 { complete = true }
        }
        .onAppear {
            if call.counter >= 2 { reachedTwo = true }
        }
        .sensoryFeedback(.success, trigger: complete)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: call.counter)
    }

    private func key(_ name: String, _ delta: Int) -> some View {
        Button { call.counter += delta } label: {
            Image(systemName: name).font(.system(size: 22, weight: .bold))
                .frame(width: 56, height: 56)
                .foregroundStyle(delta > 0 ? .black : DiveInk.pearl)
                .background(delta > 0 ? DiveInk.flare : DiveInk.base, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityIdentifier("practice." + name)
    }
}

private struct AnswerPreview: View {
    let answer: String
    let expand: () -> Void
    let clear: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Button(action: expand) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 7) {
                        Label("Skydive", systemImage: "text.bubble.fill")
                        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption2)
                    }.foregroundStyle(DiveInk.flare).font(.subheadline.bold())
                    Text(verbatim: answer).lineLimit(3).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading).privacySensitive()
                }
                .padding(.vertical, 17).padding(.leading, 19)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .accessibilityHint("Read the full answer.")
            Button(action: clear) {
                Image(systemName: "xmark").font(.footnote.bold())
                    .frame(width: 45, height: 45).contentShape(Circle())
            }
            .foregroundStyle(DiveInk.muted).accessibilityLabel("Clear answer").padding(4)
        }
        .buttonStyle(.plain).panel()
    }
}

private struct AnswerSheet: View {
    @ObservedObject var call: Call
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: call.answer ?? "")
                    .font(.body).lineSpacing(5).textSelection(.enabled).privacySensitive()
                    .frame(maxWidth: .infinity, alignment: .leading).padding(23)
            }
            .background(DiveInk.base.ignoresSafeArea())
            .navigationTitle("Skydive").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear answer", systemImage: "trash", role: .destructive, action: call.clearAnswer)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                if call.isSharing {
                    Button { call.end(); dismiss() } label: {
                        Label("End session", systemImage: "stop.fill")
                    }.buttonStyle(DiveButton()).padding(20)
                }
            }
        }
        .fontDesign(.rounded).tint(DiveInk.flare).preferredColorScheme(.dark)
    }
}
