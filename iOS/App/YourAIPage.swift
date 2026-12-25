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

    var body: some View {
        FlightSection(
            title: "视觉操控引擎",
            footer: "全程锁定单核 DeepSeek V4.1 Flash，确保多步与多轮前缀缓存 100% 连续命中不断裂（闲时缓存仅 ¥0.02/百万）。思考深度自动变速：首帧看屏规划与遇阻破局时自动开启轻度思考，常规步零思考极速执行。",
            inset: 18
        ) {
            FlightRow(
                title: "DeepSeek V4.1 Flash (VLM)",
                note: "闲时 ¥1/¥4（缓存 ¥0.02）· 忙时 ¥2/¥8（缓存 ¥0.04）· 单核自动变速",
                icon: "sparkles",
                hue: .lilac
            )
        }
        FlightSection(title: "语音链路") {
            FlightRow(title: "语音识别", note: "豆包流式 ASR 2.0（免费额度内 ¥0）", icon: "ear.fill", hue: .rose)
            FlightRow(title: "语音播报", note: "seed-tts-2.0 · Vivi 2.0（¥0.0003/字）", icon: "speaker.wave.2.fill", hue: .mint)
        }
    }
}
