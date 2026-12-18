import SwiftUI

enum DiveInk {
    static let base = Color(red: 0.021, green: 0.036, blue: 0.079)
    static let panel = Color(red: 0.069, green: 0.101, blue: 0.174)
    static let muted = Color(red: 0.64, green: 0.72, blue: 0.852)
    static let pearl = Color(red: 0.97, green: 0.982, blue: 1)
    static let flare = Color(red: 0.38, green: 0.755, blue: 1)
    static let ocean = Color(red: 0.074, green: 0.39, blue: 1)
    static let metal = LinearGradient(
        colors: [.white, .white.opacity(0.92), Color(white: 0.65), .white, Color(white: 0.83), Color(white: 0.55)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    static let signal = LinearGradient(
        colors: [Color(red: 0.83, green: 0.98, blue: 1), flare, ocean],
        startPoint: .top, endPoint: .bottomTrailing
    )
}

/// A tilted phone for the device setup diagrams.
struct DiveMark: View {
    let height: CGFloat

    var body: some View {
        let u = height / 730
        ZStack {
            RoundedRectangle(cornerRadius: 125*u).fill(DiveInk.metal)
            RoundedRectangle(cornerRadius: 82*u)
                .fill(LinearGradient(colors: [Color(white: 0.17), .black], startPoint: .topLeading, endPoint: .bottom))
                .padding(46*u)
            Capsule().fill(.white).frame(width: 120*u, height: 32*u).offset(y: -271*u)
            HStack(spacing: 47*u) {
                ForEach(0..<3) { i in
                    Capsule().fill(DiveInk.signal).frame(width: 70*u, height: (i == 1 ? 374 : 174)*u)
                        .offset(y: i == 1 ? 0 : -18*u)
                }
            }
            .shadow(color: DiveInk.ocean.opacity(0.54), radius: 48*u)
            .offset(y: 42*u)
        }
        .frame(width: 478*u, height: height)
        .rotationEffect(.degrees(12))
        .accessibilityHidden(true)
    }
}

/// A small, local meter. The capture pipeline already publishes normalized peak levels.
/// The Mac dashboard uses one frozen pose so it never needs to load a shader library.
struct VoiceOrb: View {
    let level: Double
    let live: Bool
    let paused: Bool
    var interrupted = false

    @Environment(\.displayScale) private var scale

    var body: some View {
        artwork
            .aspectRatio(1, contentMode: .fit)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Microphone level")
            .accessibilityValue("\(Int(level * 100)) percent")
            .accessibilityHidden(!live)
    }

    @ViewBuilder private var artwork: some View {
        #if os(iOS)
        LightTimeline(level: level, live: live, paused: paused) { light in
            GeometryReader { space in
                Color.white.colorEffect(
                    ShaderLibrary.diveOrb(.float(max(1, space.size.width)), .float(light.elapsed),
                        .float(light.amplitude), .float(live ? 1 : interrupted ? -1 : 0),
                        .float(light.flow), .float(scale))
                )
            }
        }
        #else
        if let image = Bundle.main.image(forResource: "Orb") {
            Image(nsImage: image).resizable()
        } else {
            DiveMark(height: 48)
        }
        #endif
    }
}

#if os(iOS)
private struct LightTimeline<Content: View>: View {
    let level: Double
    let live: Bool
    let paused: Bool
    @ViewBuilder let content: (VoiceLightFrame) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var driver = VoiceLight()

    var body: some View {
        let still = paused || phase != .active
        TimelineView(.animation(minimumInterval: 1.0 / (live ? 30 : 24), paused: reduceMotion || still)) { tick in
            content(driver.sample(time: tick.date.timeIntervalSinceReferenceDate, level: level,
                                  live: live, paused: still, reduced: reduceMotion))
        }
    }
}

/// Pal Chat's VoiceGlowKit mobile preset. Restrict the render area to the
/// lower display, take levels from Call, and stop the clock behind sheets.
struct VoiceEdge: View {
    let level: Double
    let paused: Bool
    @State private var engine = VoiceGlowEngine()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    // Preserve the mobile preset's curved band and multicolour wash.
    // The cool palette keeps the light close to the small lens.
    private static let options: VoiceGlowOptions = {
        var options = VoiceGlowOptions()
        options.hueRange = 16
        options.colors = [
            .init(224, 83, 180), .init(48, 185, 255), .init(151, 93, 255),
            .init(41, 219, 152), .init(67, 113, 255), .init(81, 103, 255), .init(49, 205, 192)
        ]
        return options
    }()

    var body: some View {
        GeometryReader { screen in
            let height = min(562, screen.size.height * 0.62)
            let size = CGSize(width: screen.size.width, height: height)
            let still = paused || phase != .active
            TimelineView(.animation(minimumInterval: 1.0/30, paused: still || reduceMotion)) { tick in
                let config = VoiceGlowConfig(type: .mobile, options: Self.options, dark: true,
                                             colorVariant: .colorful, cornerRadius: 55, reducedMotion: reduceMotion)
                let frame = render(at: tick.date, size: size, config: config)
                VoiceGlowLayers(frame: frame, config: config, size: size)
            }
            .frame(width: size.width, height: height)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                         .init(color: .black, location: 0.24)], startPoint: .top, endPoint: .bottom))
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func render(at date: Date, size: CGSize, config: VoiceGlowConfig) -> VoiceGlowFrame {
        // Call has a log-normalized peak instead of an RMS meter. Reduce Motion
        // uses one fixed pose and never advances the hue or the band.
        let gain = max(0, min(1, level))
        let input = VoiceGlowInput(level: gain * gain * 0.92, bands: nil,
                                   motion: .rest, active: true, mood: nil)
        if reduceMotion { return Self.stillFrame }
        return engine.step(time: date.timeIntervalSinceReferenceDate, input: input, config: config, size: size)
    }

    private static let stillFrame: VoiceGlowFrame = {
        let model = VoiceGlowEngine()
        let config = VoiceGlowConfig(type: .mobile, options: Self.options, dark: true,
                                     colorVariant: .colorful, cornerRadius: 55, reducedMotion: true)
        let input = VoiceGlowInput(level: 0.26, bands: nil, motion: .rest, active: true, mood: nil)
        var frame = VoiceGlowFrame()
        for n in 0..<20 {
            frame = model.step(time: Double(n)/20, input: input, config: config, size: CGSize(width: 390, height: 490))
        }
        return frame
    }()
}
#endif

/// Small, device-specific diagrams let the user know which screen to look at.
struct GuideDrawing: View {
    let step: SetupStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false

    var body: some View {
        ZStack {
            RadialGradient(colors: [DiveInk.ocean.opacity(0.28), .clear], center: .center,
                           startRadius: 2, endRadius: 155)
                .frame(width: 320, height: 320)
            switch step {
            case .network, .pair, .mac, .remote:
                computer
            case .developer, .control, .share, .shortcut:
                phone
            case .tryIt:
                VoiceOrb(level: 0.35, live: true, paused: false).frame(width: 158, height: 158)
            }
        }
        .frame(maxWidth: .infinity).frame(height: 128)
        .accessibilityHidden(true)
        .scaleEffect(reduceMotion || entered ? 1 : 0.86)
        .opacity(reduceMotion || entered ? 1 : 0.25)
        .onAppear { withAnimation(reduceMotion ? nil : .smooth(duration: 0.38)) { entered = true } }
    }

    private var computer: some View {
        VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: [DiveInk.ocean.opacity(0.48), DiveInk.base],
                                     startPoint: .topLeading, endPoint: .bottom))
                .overlay {
                    if step == .network {
                        VoiceOrb(level: 0, live: false, paused: false).frame(width: 94, height: 94)
                    } else {
                        Image(systemName: step == .pair ? "qrcode" : step.symbol)
                            .font(.system(size: 43, weight: .medium))
                            .foregroundStyle(step == .pair ? .white : DiveInk.flare)
                    }
                }
                .overlay(alignment: .top) {
                    UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3)
                        .fill(.black).frame(width: 23, height: 8)
                }
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.black, lineWidth: 4))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(DiveInk.metal, lineWidth: 1.2))
                .frame(width: 154, height: 99)
            UnevenRoundedRectangle(bottomLeadingRadius: 7, bottomTrailingRadius: 7)
                .fill(DiveInk.metal).frame(width: 190, height: 7)
                .overlay(alignment: .top) {
                    Capsule().fill(.black.opacity(0.37)).frame(width: 36, height: 2)
                }
        }
        .rotation3DEffect(.degrees(-13), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
        .rotationEffect(.degrees(-4))
        .shadow(color: DiveInk.ocean.opacity(0.32), radius: 19, y: 10)
    }

    private var phone: some View {
        RoundedRectangle(cornerRadius: 17)
            .fill(LinearGradient(colors: [DiveInk.ocean.opacity(0.64), DiveInk.base], startPoint: .topLeading, endPoint: .bottom))
            .frame(width: 62, height: 123)
            .overlay(alignment: .top) {
                Capsule().fill(.black).frame(width: 20, height: 5).padding(.top, 7)
            }
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(DiveInk.metal, lineWidth: 2))
            .overlay {
                switch step {
                case .developer:
                    Capsule().fill(DiveInk.flare).frame(width: 40, height: 25)
                        .overlay(Circle().fill(.white).padding(2).offset(x: 7.5))
                case .control:
                    HStack(spacing: 5) {
                        ForEach(0..<4) { _ in Circle().fill(DiveInk.flare).frame(width: 6, height: 6) }
                    }
                default:
                    Image(systemName: step == .share ? "mic.fill" : "waveform")
                        .font(.system(size: 26)).foregroundStyle(DiveInk.signal)
                }
            }
            .overlay(alignment: .leading) {
                if step == .shortcut {
                    Capsule().fill(DiveInk.flare).frame(width: 4, height: 15)
                        .shadow(color: DiveInk.ocean, radius: 6)
                        .offset(x: -3, y: -31)
                }
            }
            .rotationEffect(.degrees(step == .shortcut ? 12 : -8))
            .shadow(color: DiveInk.ocean.opacity(0.31), radius: 14, y: 9)
    }
}
