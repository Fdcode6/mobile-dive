import SwiftUI

/// 火山引擎（方舟 Ark + 豆包语音 OpenSpeech）配置页。
struct DoubaoPage: View {
    let save: (DoubaoConfig) async -> String?
    let close: () -> Void
    @State private var arkKey = ""
    @State private var speechKey = ""
    @State private var appID = "2693381090"
    @State private var speaker = DoubaoTTSProtocol.defaultSpeaker
    @State private var trouble: String?
    @State private var checking = false

    var body: some View {
        FlightPage(title: "火山引擎", id: "doubao.done", close: close) {
            VStack(alignment: .leading, spacing: 8) {
                Text("豆包全链路").font(.title.weight(.bold)).tracking(-0.8).accessibilityAddTraits(.isHeader)
                Text("视觉操控（专属高速 / 标准可切）+ 流式语音识别 2.0 + 语音合成 Vivi 2.0。")
                    .foregroundStyle(FlightPalette.detail).lineSpacing(3)
            }
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 6)

            FlightSection(title: "火山方舟（Ark）", footer: "仅保存在本机 Keychain，不离开你的 iPhone。") {
                field("Ark API Key", text: $arkKey, secure: true, id: "doubao.ark")
            }
            FlightSection(title: "豆包语音（OpenSpeech）", footer: "流式识别 2.0 与语音合成 2.0（Vivi 2.0）共用此 API Key。") {
                field("语音 API Key", text: $speechKey, secure: true, id: "doubao.speech")
                field("APP ID", text: $appID, secure: false, id: "doubao.appid")
                field("音色 ID", text: $speaker, secure: false, id: "doubao.speaker")
            }
            FlightSection {
                FlightRow(title: "默认模型", note: "Doubao-Seed 2.0 Lite (GUI LTS)（推荐 · 默认高速）", icon: "hand.tap.fill", hue: .sky)
                FlightRow(title: "语音播报", note: "seed-tts-2.0 · Vivi 2.0（失败自动回落系统语音）", icon: "speaker.wave.2.fill", hue: .mint)
            }
        } bottom: {
            VStack(spacing: 6) {
                if let trouble {
                    Text(trouble).font(.subheadline.weight(.medium)).multilineTextAlignment(.center).padding(.bottom, 4)
                        .accessibilityIdentifier("doubao.trouble")
                }
                Button(checking ? "正在验证…" : "验证并保存", action: submit)
                    .buttonStyle(FlightButton())
                    .disabled(checking)
                    .accessibilityIdentifier("doubao.save")
            }
            .frame(maxWidth: 370).frame(maxWidth: .infinity).padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 6)
        }
        .onAppear {
            if let saved = DoubaoVault.read() {
                arkKey = saved.arkKey
                speechKey = saved.speechKey
                appID = saved.appID.isEmpty ? "2693381090" : saved.appID
                speaker = saved.speaker.isEmpty ? DoubaoTTSProtocol.defaultSpeaker : saved.speaker
            }
        }
    }

    @ViewBuilder private func field(_ title: String, text: Binding<String>, secure: Bool, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(FlightPalette.detail)
            if secure {
                SecureField(title, text: text)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier(id)
            } else {
                TextField(title, text: text)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier(id)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private func submit() {
        let config = DoubaoConfig(
            arkKey: arkKey.trimmingCharacters(in: .whitespacesAndNewlines),
            speechKey: speechKey.trimmingCharacters(in: .whitespacesAndNewlines),
            appID: appID.trimmingCharacters(in: .whitespacesAndNewlines),
            speaker: speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard config.hasArk else {
            trouble = "请先填写火山方舟 API Key。"
            return
        }
        checking = true
        trouble = nil
        Task {
            trouble = await save(config)
            checking = false
        }
    }
}
