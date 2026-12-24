import SwiftUI

/// 火山方舟主力视觉模型选择。思考深度全程自动托管（平时极速秒点，卡壳自动开启轻度思考破局）。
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

    var body: some View {
        FlightSection(
            title: "选择视觉模型",
            footer: "推荐保持「智能自动调度」：日常任务自动用 DeepSeek 极速省钱（一轮仅 1~2 分钱），遇到跨 App 复杂任务或点偏卡壳时自动阶梯升档到 2.2 Turbo 与 2.1 Pro。推理思考已全程自动托管（平时极速响应，遇卡壳自动开启轻度思考破局）。",
            inset: 18
        ) {
            Pick(
                title: "智能自动调度",
                note: "日常 DeepSeek 先锋极速省钱 · 复杂任务或点偏自动升档 2.2 Turbo → 2.1 Pro",
                badge: "推荐",
                chosen: setup.autoRouting
            ) {
                setup.autoRouting = true
            }
            ForEach(RouterModel.doubaoTested) { model in
                Pick(title: "\(model.name)", note: "\(Self.note(for: model))",
                     badge: nil,
                     chosen: !setup.autoRouting && model.id == setup.hands.id) {
                    setup.autoRouting = false
                    setup.hands = model
                }
            }
        }
        FlightSection(title: "语音链路") {
            FlightRow(title: "语音识别", note: "豆包流式 ASR 2.0（免费额度内 ¥0）", icon: "ear.fill", hue: .rose)
            FlightRow(title: "语音播报", note: "seed-tts-2.0 · Vivi 2.0（¥0.0003/字）", icon: "speaker.wave.2.fill", hue: .mint)
        }
    }

    private static func note(for model: RouterModel) -> String {
        switch model.id {
        case "doubao-seed-2-2-turbo-261215":
            return "固定使用 · 约 1.8s · 输入 ¥3 / 输出 ¥15（缓存 ¥0.15）· 均衡主力"
        case "deepseek-v4-1-flash-261214":
            return "固定使用 · 约 1.5s · 闲时 ¥1/¥4、忙时 ¥2/¥8 · 反应最快最省钱"
        case "doubao-seed-2-1-pro-260915":
            return "固定使用 · 约 2.2s · 输入 ¥6 / 输出 ¥30 · 旗舰最高智商"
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
