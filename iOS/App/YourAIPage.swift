import SwiftUI

/// 豆包（火山引擎）模型与推理通道选择。所有设置从下一次通话生效。
struct YourAIPage: View {
    let brain: Brain
    let use: (Brain) -> Void
    var embedded: Bool = false
    let close: () -> Void
    @State private var doubao = RouterSetup.doubaoSaved

    var body: some View {
        FlightPage(title: "AI 模型", id: "ai.done", embedded: embedded, close: close) {
            DoubaoSections(setup: $doubao)
        }
        .onAppear { if brain != .doubao { use(.doubao) } }
        .onChange(of: doubao) { _, next in RouterSetup.doubaoSaved = next }
    }
}

private struct DoubaoSections: View {
    @Binding var setup: RouterSetup

    private enum ThinkingChoice: String, CaseIterable, Identifiable {
        case auto, low, medium, high
        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: return "自动"
            case .low: return "轻度"
            case .medium: return "中度"
            case .high: return "深度"
            }
        }
    }

    private var thinkingBinding: Binding<ThinkingChoice> {
        Binding(
            get: {
                switch setup.tuning.thinking {
                case nil, .off, .minimal: return .auto
                case .low: return .low
                case .medium: return .medium
                case .high: return .high
                }
            },
            set: { next in
                var t = setup.tuning
                switch next {
                case .auto: t.thinking = nil
                case .low: t.thinking = .low
                case .medium: t.thinking = .medium
                case .high: t.thinking = .high
                }
                setup.tuning = t
            }
        )
    }

    private var thinkingDescription: String {
        switch thinkingBinding.wrappedValue {
        case .auto:
            return "平时走极速档（minimal）追求最快响应；若守卫发现画面卡壳或反复兜圈，会临时自动抬升到轻度思考破局。"
        case .low:
            return "每一步都会先做简短视觉思考（low），比极速仅慢约 0.3~0.6 秒，显著减少认错页面和误点，日常推荐尝试。"
        case .medium:
            return "中等思考深度（medium），适合跨多个 App、多层菜单等复杂任务，响应速度略慢（2.2 Turbo 会自动映射为 high）。"
        case .high:
            return "最强深度推理（high），每步会仔细规划再动手，最稳但单步耗时和 Token 消耗明显更高。"
        }
    }

    var body: some View {
        FlightSection(title: "推理通道", footer: "高速仅调用 mobile-dive 专属接入点，不影响账号内其他项目；单价约为标准档 2 倍，触发限流自动降级回标准档。", inset: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("推理通道", selection: $setup.fast) {
                    Text("高速 (Fast)").tag(true)
                    Text("常规标准").tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("ai.doubao.tier")
                Text(setup.fast
                     ? (setup.hands.supportsDoubaoFast
                        ? "当前使用专属极速接入点：\(RouterModel.doubaoFastEndpoints[setup.hands.id] ?? "")"
                        : "当前所选模型暂未配置专属极速接入点，将自动回退标准档。")
                     : "当前显式使用标准档（service_tier: default），更省费用。")
                    .font(.footnote)
                    .foregroundStyle(FlightPalette.detail)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        FlightSection(title: "思考深度", footer: "所有设置从下一次语音操控生效；思考深度越高，看图与判断越准，但每步等待时间也会相应增加。", inset: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("思考深度", selection: thinkingBinding) {
                    ForEach(ThinkingChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("ai.doubao.thinking")
                Text(thinkingDescription)
                    .font(.footnote)
                    .foregroundStyle(FlightPalette.detail)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        FlightSection(title: "选择豆包视觉模型", footer: "LTS = 长期稳定版；GUI = 专门优化了找按钮与点击坐标；前 3 个已开通专属高速接入点。", inset: 18) {
            ForEach(Self.orderedModels) { model in
                Pick(title: "\(model.name)", note: "\(Self.note(for: model, fast: setup.fast))",
                     badge: model.id == Self.recommendedID ? "推荐" : nil,
                     chosen: model.id == setup.hands.id) { setup.hands = model }
            }
        }
        FlightSection(title: "语音链路") {
            FlightRow(title: "语音识别", note: "豆包流式 ASR 2.0（volc.seedasr.sauc.duration）", icon: "ear.fill", hue: .rose)
            FlightRow(title: "语音播报", note: "seed-tts-2.0 · Vivi 2.0", icon: "speaker.wave.2.fill", hue: .mint)
        }
    }

    private static let recommendedID = "doubao-seed-2-0-lite-260428"
    private static var orderedModels: [RouterModel] {
        RouterModel.doubaoTested.sorted { ($0.id == recommendedID ? 0 : 1) < ($1.id == recommendedID ? 0 : 1) }
    }

    private static func note(for model: RouterModel, fast: Bool) -> String {
        switch model.id {
        case "doubao-seed-2-0-lite-260428":
            return "\(fast ? "高速约 1.1s" : "标准约 2.5s") · 默认推荐 · GUI 操控专精，复杂 App 更准"
        case "doubao-seed-2-1-lite-260915":
            return "\(fast ? "高速约 1.0s" : "标准约 1.7s") · 综合均衡 · 速度与理解不错"
        case "doubao-seed-2-0-mini-260428":
            return "\(fast ? "高速约 1.1s" : "标准约 1.1s") · 最省钱 · 长期稳定，适合简单跳转"
        case "doubao-seed-2-2-turbo-261215":
            return "仅标准档 · 规划理解强，但暂不支持高速且稍贵"
        case "doubao-seed-2-1-turbo-260628":
            return "仅标准档 · 高配界面操控，费用较高"
        default:
            return model.id
        }
    }
}

private struct Pick: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey
    var badge: LocalizedStringKey? = nil
    let chosen: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title).font(.body.weight(.medium))
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(FlightPalette.sea, in: Capsule())
                        }
                    }
                    Text(note).font(.footnote).foregroundStyle(FlightPalette.detail)
                }
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                if chosen { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(FlightPalette.sea) }
            }
            .padding(.horizontal, 18).padding(.vertical, 13).contentShape(Rectangle())
        }
        .buttonStyle(RowButton()).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
