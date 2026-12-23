import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 1:1 对齐豆包 iOS 清爽高对比色板（日间纯白画布 + 柔灰 AI 气泡 + 清透豆包蓝 / 夜间深炭黑）。
enum FlightPalette {
    private static func dynamic(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        #if canImport(UIKit)
        Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #else
        Color(red: light.0, green: light.1, blue: light.2)
        #endif
    }

    static let bg = dynamic(light: (1.0, 1.0, 1.0), dark: (0.067, 0.071, 0.078))              // #FFFFFF / #111214（主聊天画布）
    static let sheet = dynamic(light: (0.961, 0.965, 0.973), dark: (0.067, 0.071, 0.078))     // #F5F6F8 / #111214（设置/说明分组底色）
    static let card = dynamic(light: (1.0, 1.0, 1.0), dark: (0.114, 0.122, 0.141))            // #FFFFFF / #1D1F24（分组卡片底色）
    static let surface = dynamic(light: (0.961, 0.965, 0.973), dark: (0.114, 0.122, 0.141))   // #F5F6F8 / #1D1F24（AI 气泡 / 轻灰表面）
    static let surfaceSoft = dynamic(light: (0.925, 0.933, 0.949), dark: (0.157, 0.169, 0.196)) // #ECEEF2 / #282B32（次级胶囊）
    static let border = dynamic(light: (0.902, 0.910, 0.925), dark: (0.176, 0.188, 0.220))    // #E6E8EC / #2D3038（细描边）
    static let ink = dynamic(light: (0.094, 0.102, 0.122), dark: (0.949, 0.957, 0.969))       // #181A1F / #F2F4F7（主文字与单色图标）
    static let detail = dynamic(light: (0.420, 0.447, 0.502), dark: (0.612, 0.639, 0.686))    // #6B7280 / #9CA3AF（次要文字）
    static let quiet = dynamic(light: (0.604, 0.627, 0.671), dark: (0.451, 0.478, 0.533))     // #9AA0AB / #737A88（弱提示与时间）
    static let action = dynamic(light: (0.200, 0.533, 1.0), dark: (0.231, 0.565, 1.0))        // #3388FF / #3B90FF（豆包清透天蓝）
    static let actionDeep = dynamic(light: (0.149, 0.455, 0.922), dark: (0.353, 0.643, 1.0))  // #2674EB / #5AA4FF
    static let actionSoft = dynamic(light: (0.929, 0.957, 1.0), dark: (0.094, 0.165, 0.267))  // #EDF4FF / #182A44（豆包操作底色）
    static let lilacSoft = dynamic(light: (0.949, 0.945, 0.996), dark: (0.153, 0.157, 0.267)) // #F2F1FE / #272844
    static let sea = dynamic(light: (0.071, 0.580, 0.400), dark: (0.204, 0.827, 0.600))       // #129466 / #34D399
    static let seaBright = Color(red: 0.082, green: 0.722, blue: 0.494)                       // #15B87E
    static let seaSoft = dynamic(light: (0.914, 0.976, 0.949), dark: (0.078, 0.196, 0.161))   // #E9F9F2 / #143229
    static let warn = dynamic(light: (0.831, 0.455, 0.067), dark: (0.984, 0.749, 0.141))      // #D47411 / #FBBF24
    static let warnSoft = dynamic(light: (1.0, 0.965, 0.910), dark: (0.212, 0.161, 0.086))    // #FFF6E8 / #362916
    static let danger = dynamic(light: (0.878, 0.239, 0.282), dark: (0.984, 0.443, 0.522))    // #E03D48 / #FB7185
    static let dangerSoft = dynamic(light: (1.0, 0.933, 0.937), dark: (0.235, 0.114, 0.145))  // #FFEEEF / #3C1D25
}

/// 纯净无干扰画布（对齐豆包纯白 / 深炭黑）。
struct FlightSky: View {
    var calm = false
    var grouped = false
    var body: some View {
        (grouped ? FlightPalette.sheet : FlightPalette.bg)
            .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// 小白助手动漫卡通品牌头像（基于 Mac Code Pro 原版小白融合 AI 语音耳麦微调）。
struct XiaobaiMark: View {
    var size: CGFloat = 24
    var showBadge = false

    var body: some View {
        let side = showBadge ? size * 1.45 : size
        let radius = side * 0.26
        Group {
            #if canImport(UIKit)
            if UIImage(named: "XiaobaiAvatar") != nil {
                Image("XiaobaiAvatar")
                    .resizable()
                    .scaledToFill()
            } else {
                fallbackVector
            }
            #else
            fallbackVector
            #endif
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(FlightPalette.border.opacity(0.85), lineWidth: showBadge ? 1 : 0.75)
        )
    }

    private var fallbackVector: some View {
        ZStack {
            FlightPalette.surface
            RoundedRectangle(cornerRadius: size * 0.17, style: .continuous)
                .fill(FlightPalette.seaBright)
                .frame(width: size * 0.34, height: size * 0.56)
                .rotationEffect(.degrees(-28))
                .offset(x: -size * 0.17, y: size * 0.12)
            RoundedRectangle(cornerRadius: size * 0.17, style: .continuous)
                .fill(FlightPalette.action)
                .frame(width: size * 0.34, height: size * 0.88)
                .rotationEffect(.degrees(26))
                .offset(x: size * 0.13, y: 0)
        }
    }
}

struct FlightButton: ButtonStyle {
    enum Tone { case primary, quiet, danger }
    let tone: Tone
    let large: Bool
    init(_ tone: Tone = .primary, large: Bool = false) {
        self.tone = tone
        self.large = large
    }
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeBody(configuration: Configuration) -> some View {
        let fg: Color = switch tone {
        case .primary: .white
        case .quiet: FlightPalette.ink
        case .danger: FlightPalette.danger
        }
        let bg: Color = switch tone {
        case .primary: FlightPalette.action
        case .quiet: FlightPalette.surface
        case .danger: FlightPalette.dangerSoft
        }
        let stroke: Color = switch tone {
        case .primary: .clear
        case .quiet: FlightPalette.border
        case .danger: .clear
        }
        configuration.label
            .font(large ? .headline.weight(.semibold) : .subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, large ? 14 : 11)
            .frame(maxWidth: .infinity, minHeight: large ? 52 : 44)
            .foregroundStyle(fg)
            .background(bg, in: Capsule())
            .overlay(Capsule().stroke(stroke, lineWidth: 1))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduced ? 0.98 : 1)
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.86 : 1)
            .animation(reduced ? nil : .smooth(duration: 0.15), value: configuration.isPressed)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

struct FlightTextButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.medium)).foregroundStyle(FlightPalette.action)
            .padding(.horizontal, 6).frame(minHeight: 40).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
}

struct FlightPointer: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0.04, y: 0.33))
        p.addCurve(
            to: CGPoint(x: 0.34, y: 0.035), control1: CGPoint(x: -0.03, y: 0.1),
            control2: CGPoint(x: 0.104, y: -0.045))
        p.addLine(to: CGPoint(x: 0.845, y: 0.24))
        p.addCurve(
            to: CGPoint(x: 0.86, y: 0.62), control1: CGPoint(x: 1.045, y: 0.306),
            control2: CGPoint(x: 1.03, y: 0.563))
        p.addLine(to: CGPoint(x: 0.739, y: 0.653))
        p.addQuadCurve(to: CGPoint(x: 0.645, y: 0.752), control: CGPoint(x: 0.659, y: 0.674))
        p.addLine(to: CGPoint(x: 0.616, y: 0.857))
        p.addCurve(
            to: CGPoint(x: 0.232, y: 0.844), control1: CGPoint(x: 0.561, y: 1.045),
            control2: CGPoint(x: 0.303, y: 1.037))
        p.closeSubpath()
        return p.applying(
            CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width, y: rect.height))
    }
}

struct FlightBob: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View { content }
}

/// 引导页与设置页使用的动漫小白品牌头像（支持右下角状态角标）。
struct FlightCloud: View {
    var symbol: String? = nil
    var level: Double = 0
    var live = false
    var moving = false
    var paused = false

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack(alignment: .bottomTrailing) {
                XiaobaiMark(size: side)
                if let symbol {
                    let badge = max(22, side * 0.32)
                    Image(systemName: symbol)
                        .font(.system(size: badge * 0.52, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: badge, height: badge)
                        .background(symbol == "checkmark" ? FlightPalette.sea : FlightPalette.danger, in: Circle())
                        .overlay(Circle().stroke(FlightPalette.sheet, lineWidth: 2))
                        .offset(x: 3, y: 3)
                }
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }
}
