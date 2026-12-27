import SwiftUI

/// 火山方舟单核视觉引擎与语音链路说明（全程保持前缀缓存不断裂，自动托管思考变速）。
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

    private func note(for candidate: RouterModel) -> LocalizedStringKey {
        if candidate.id.hasPrefix("doubao-seed-2-2-turbo") {
            return "高准度可选 · 全天 ¥3/¥15（缓存 ¥0.15）· 平时 minimal 极速，遇阻自动升 low"
        }
        return "默认主力 · 闲时 ¥1/¥4（缓存 ¥0.02）/ 忙时 ¥2/¥8 · 默认 low，遇阻升 high"
    }

    var body: some View {
        FlightSection(
            title: "视觉操控引擎",
            footer: "单次任务全程锁定所选单核引擎，确保多步前缀缓存连续命中不断裂。默认采用高性价比 DeepSeek V4.1 Flash，复杂任务也可手动切换 Doubao-Seed 2.2 Turbo。",
            inset: 18
        ) {
            ForEach(RouterModel.doubaoTested) { candidate in
                let picked = setup.hands.id == candidate.id
                Button {
                    var next = setup
                    next.hands = candidate
                    setup = next
                } label: {
                    FlightRow(
                        title: LocalizedStringKey(candidate.name),
                        note: note(for: candidate),
                        icon: candidate.id.hasPrefix("doubao-seed-2-2-turbo") ? "bolt.sparkles.fill" : "sparkles",
                        hue: candidate.id.hasPrefix("doubao-seed-2-2-turbo") ? .sky : .lilac
                    ) {
                        if picked {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(FlightPalette.action)
                        }
                    }
                }
                .buttonStyle(RowButton())
            }
        }
        FlightSection(title: "语音链路") {
            FlightRow(title: "语音识别", note: "豆包流式 ASR 2.0（免费额度内 ¥0）", icon: "ear.fill", hue: .rose)
            FlightRow(title: "语音播报", note: "seed-tts-2.0 · Vivi 2.0（¥0.0003/字）", icon: "speaker.wave.2.fill", hue: .mint)
        }
    }
}
