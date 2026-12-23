import AVFAudio
import SwiftUI
import UserNotifications

/// 关闭设置页后需要回到首页执行的动作。
enum SettingsStep { case signIn, pair, test, check, guide, forget }

/// 语音播报与收音偏好，保存在本机。
enum SpeechChoice {
    static let speaks = "flight.speaks", better = "flight.betterVoice", listens = "flight.listensWhileSpeaking"
    static var aloud: Bool {
        if let saved = UserDefaults.standard.object(forKey: speaks) as? Bool { return saved }
        // 本机打包内置了豆包语音密钥时，默认开启 Vivi 2.0 语音播报。
        let raw = (Bundle.main.object(forInfoDictionaryKey: "VolcSpeechAPIKey") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return !raw.isEmpty && !raw.hasPrefix("$(")
    }
    /// 播报时保持收音（已增强回声过滤，支持外放随时开口打断）。
    static var open: Bool { UserDefaults.standard.object(forKey: listens) as? Bool ?? true }
}

struct SettingsPage: View {
    let paired: Bool
    let signedIn: Bool
    let canSignIn: Bool
    let brain: Brain
    let use: (Brain) -> Void
    let go: (SettingsStep) -> Void
    var clearHistory: (() -> Void)? = nil
    var historyCount: Int = 0
    var historyExport: String? = nil
    var embedded: Bool = false
    let signOut: () -> Void
    let close: () -> Void
    @Environment(\.scenePhase) private var scene
    @State private var microphone = AVAudioApplication.shared.recordPermission
    @State private var alerts: UNAuthorizationStatus?
    @State private var choosing = false
    @State private var doubao = RouterSetup.doubaoSaved
    private var unknown: Bool { alerts == nil || alerts == .notDetermined }

    var body: some View {
        FlightPage(title: "设置", embedded: embedded, close: close) {
            SettingsSummary(paired: paired, signedIn: signedIn, muted: microphone == .denied)
            FlightSection {
                Status(title: "本机配对", icon: "iphone", hue: .sky, state: paired ? "已配对" : "去配对", good: paired,
                    id: "settings.pair") { go(.pair) }
                Button { choosing = true } label: {
                    FlightRow(title: "AI 模型", note: "豆包（\(doubao.hands.name) · \(doubao.fast && doubao.hands.supportsDoubaoFast ? "高速" : "标准")）", icon: "sparkles", hue: .lilac) { RowArrow() }
                }
                .buttonStyle(RowButton()).accessibilityIdentifier("settings.brain")
                Status(title: "火山引擎", icon: "person.fill", hue: .mint, state: signedIn ? "已连接" : "去配置", good: signedIn,
                    id: "account") { go(.signIn) }
                Status(title: "麦克风", note: microphone == .undetermined ? "首次开始通话时由系统请求权限" : nil,
                    icon: "mic.fill", hue: .rose, state: microphone == .granted ? "已开启" : microphone == .denied ? "去开启" : nil,
                    good: microphone == .granted ? true : microphone == .denied ? false : nil, leaves: true, id: "settings.mic",
                    action: AppSettings.open)
                Status(title: "通知", note: "用于接收高风险操作确认与暂停控制",
                    icon: "bell.fill", hue: .lilac,
                    state: alerts == .authorized ? "已开启" : unknown ? nil : "去开启",
                    good: alerts == .authorized ? true : unknown ? nil : false, leaves: true, id: "notifications",
                    action: AppSettings.notifications)
            }
            SettingsVoice()
            SettingsQuickLaunch()
            if paired {
                FlightSection(title: "排查与工具",
                    footer: "检查时会启用临时本地 VPN，可能会短暂断开你的其他 VPN，不会共享屏幕或发起通话。") {
                    Step(title: "检查连接", note: "验证当前 iPhone 是否可以被控制", icon: "antenna.radiowaves.left.and.right",
                        hue: .sky, id: "check") { go(.check) }
                    Step(title: "单次点击测试", note: "验证小白助手能否准确点击目标", icon: "hand.tap.fill", hue: .lilac, id: "test") { go(.test) }
                    Step(title: "重新配对", note: "如果系统不再信任当前配对，可重新配对", icon: "link", hue: .mint, id: "settings.repair") { go(.pair) }
                    Step(title: "设置向导", note: "从头重新走一遍配置步骤", icon: "list.bullet", hue: .rose, id: "guide") { go(.guide) }
                }
            } else {
                FlightSection(title: "排查与工具") {
                    Step(title: "设置向导", note: "从头重新走一遍配置步骤", icon: "list.bullet", hue: .rose, id: "guide") { go(.guide) }
                }
            }
            SettingsAccount(paired: paired, signedIn: signedIn, historyCount: historyCount, historyExport: historyExport, clearHistory: clearHistory, forget: { go(.forget) }, signOut: signOut)
            Text("小白助手 \(Bundle.main.version)").font(.footnote).foregroundStyle(FlightPalette.detail)
                .frame(maxWidth: .infinity).textSelection(.enabled)
        }
        .sheet(isPresented: $choosing, onDismiss: { doubao = .doubaoSaved }) {
            YourAIPage(brain: brain, use: use) { choosing = false }
        }
        .task(id: scene) {
            guard scene == .active else { return }
            microphone = AVAudioApplication.shared.recordPermission
            alerts = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }
}

private struct SettingsSummary: View {
    let paired: Bool
    let signedIn: Bool
    let muted: Bool
    private var words: (title: LocalizedStringKey, note: LocalizedStringKey) {
        if !paired { return ("配置此 iPhone", "连接 Wi-Fi 完成配对后即可开始使用。") }
        if !signedIn { return ("即将就绪", "配置火山引擎密钥后即可开始语音操控。") }
        if muted { return ("无法听到你说话", "请在系统设置中开启麦克风权限。") }
        return ("一切就绪", "开始通话后直接说出你的需求即可。")
    }
    var body: some View {
        HStack(spacing: 16) {
            FlightCloud(symbol: paired && signedIn && !muted ? "checkmark" : nil, paused: true).frame(width: 74, height: 74)
            VStack(alignment: .leading, spacing: 3) {
                Text(words.title).font(.title2.weight(.bold)).tracking(-0.6).accessibilityAddTraits(.isHeader)
                Text(words.note).font(.subheadline).foregroundStyle(FlightPalette.detail)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 6).padding(.top, 4)
    }
}

private struct Status: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    let icon: String
    let hue: FlightHue
    let state: LocalizedStringKey?
    let good: Bool?
    var leaves = false
    let id: String
    let action: () -> Void

    private var row: some View {
        FlightRow(title: title, note: good == true ? nil : note, icon: icon, hue: hue) {
            if let state {
                HStack(spacing: 6) {
                    if good == true { Image(systemName: "checkmark.circle.fill").accessibilityHidden(true) }
                    Text(state)
                    if good == false { RowArrow(leaves: leaves) }
                }
                .font(.subheadline.weight(.medium)).foregroundStyle(good == true ? FlightPalette.sea : FlightPalette.action)
            }
        }
    }
    var body: some View {
        if good == false || id == "account" {
            Button(action: action) { row }.buttonStyle(RowButton()).accessibilityIdentifier("flight." + id)
        } else {
            row.accessibilityElement(children: .combine)
        }
    }
}

private struct SettingsVoice: View {
    @AppStorage(SpeechChoice.speaks) private var speaks = SpeechChoice.aloud
    @AppStorage(SpeechChoice.listens) private var listens = true
    var body: some View {
        FlightSection(title: "语音") {
            SpeakSwitch()
            if speaks {
                Switch(title: "播报时保持收音", note: "开启后外放也支持随时开口打断（已增强回声过滤）", icon: "ear.fill", hue: .rose, on: $listens)
            }
        }
    }
}

private struct SettingsQuickLaunch: View {
    @Environment(\.openURL) private var openURL
    @State private var showGuide = false
    var body: some View {
        FlightSection(
            title: "快捷启动",
            footer: "直接喊“嘿 Siri，启动小白助手”；想自定义唤醒词，在“快捷指令 → 所有快捷指令”新建并搜“小白助手”，改名为任意口令即可。"
        ) {
            Button {
                if let url = URL(string: "shortcuts://") { openURL(url) }
            } label: {
                FlightRow(
                    title: "Siri 与快捷指令",
                    note: "打开“快捷指令”查看或自定义唤醒词",
                    icon: "command",
                    hue: .sky
                ) { RowArrow(leaves: true) }
            }
            .buttonStyle(RowButton())
            .accessibilityIdentifier("flight.shortcuts")

            DisclosureGroup(isExpanded: $showGuide) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. 控制中心 / 锁屏：下拉控制中心点左上角“+” → 添加控制 → 搜“小白助手”，放一颗一键开关。")
                    Text("2. 轻点背面（折叠屏推荐）：先在“快捷指令”新建一条“启动或结束小白助手”，再到系统“设置 → 辅助功能 → 触控 → 轻点背面”绑定，任意界面敲两下机背即可唤起。")
                    Text("3. 暂停秒恢复：通话中长按灵动岛点“暂停”，30 分钟内点“继续”无需重开屏幕共享。")
                }
            } label: {
                FlightRow(
                    title: "控制中心与轻点背面",
                    note: "在任意 App 里一键唤起小白助手",
                    icon: "hand.tap",
                    hue: .mint
                )
            }
            .disclosureGroupStyle(FlightDisclosure())
        }
    }
}

struct SpeakSwitch: View {
    @AppStorage(SpeechChoice.speaks) private var speaks = SpeechChoice.aloud
    private let voice = BetterVoice.shared
    var body: some View {
        Switch(title: "语音播报回复", note: speaks ? "豆包 Vivi 2.0 实时语音播报" : "关闭后仅通过文字回复",
            icon: speaks ? "speaker.wave.2.fill" : "speaker.slash.fill", hue: .mint, on: $speaks)
            .monospacedDigit()
            .accessibilityIdentifier("flight.speak")
            .task(id: speaks) { if speaks { voice.get() } }
    }
}

struct Switch: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey
    let icon: String
    let hue: FlightHue
    @Binding var on: Bool
    var body: some View {
        FlightRow(title: title, note: note, icon: icon, hue: hue) {
            Toggle(title, isOn: $on).labelsHidden().tint(FlightPalette.sea)
        }
    }
}

private struct Step: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey
    let icon: String
    let hue: FlightHue
    let id: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            FlightRow(title: title, note: note, icon: icon, hue: hue) { RowArrow() }
        }
        .buttonStyle(RowButton()).accessibilityIdentifier("flight." + id)
    }
}

private struct SettingsAccount: View {
    let paired: Bool
    let signedIn: Bool
    let historyCount: Int
    let historyExport: String?
    let clearHistory: (() -> Void)?
    let forget: () -> Void
    let signOut: () -> Void
    @State private var clearing = false
    @State private var leaving = false
    @State private var removing = false
    var body: some View {
        if signedIn || paired || historyCount > 0 {
            FlightSection(title: "数据与账号管理",
                footer: "对话记录与配对信息仅保存在本机，豆包视觉与语音均直连你的火山引擎账号。") {
                if historyCount > 0, let historyExport, !historyExport.isEmpty {
                    ShareLink(item: historyExport) {
                        FlightRow(title: "导出聊天记录", note: "以纯文本分享或保存全部 \(historyCount) 条对话", icon: "square.and.arrow.up", hue: .sky) { RowArrow() }
                    }
                    .buttonStyle(RowButton()).accessibilityIdentifier("flight.exportHistorySettings")
                }
                if historyCount > 0, let clearHistory {
                    Button { clearing = true } label: {
                        FlightRow(title: "清空历史对话记录", note: "当前共保存 \(historyCount) 条记录", icon: "trash", hue: .rose)
                    }
                    .buttonStyle(RowButton()).accessibilityIdentifier("flight.clearHistorySettings")
                    .alert("确定清空全部 \(historyCount) 条对话记录？", isPresented: $clearing) {
                        Button("清空全部记录", role: .destructive, action: clearHistory)
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("仅删除本机保存的历史对话，不影响配对和火山引擎密钥。")
                    }
                }
                if signedIn {
                    Button { leaving = true } label: {
                        FlightRow(title: "清除火山引擎密钥", icon: "rectangle.portrait.and.arrow.right", hue: .rose)
                    }
                    .buttonStyle(RowButton()).accessibilityIdentifier("flight.logout")
                    .alert("确定清除当前保存的火山引擎密钥？", isPresented: $leaving) {
                        Button("清除密钥", role: .destructive, action: signOut)
                        Button("取消", role: .cancel) {}
                    }
                }
                if paired {
                    Button { removing = true } label: {
                        FlightRow(title: "移除本机配对", icon: "trash.fill", hue: .rose)
                    }
                    .buttonStyle(RowButton()).accessibilityIdentifier("flight.forget")
                    .alert("确定移除配对和本地 VPN？", isPresented: $removing) {
                        Button("移除配对", role: .destructive, action: forget)
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("重新配对前，应用将无法控制此 iPhone。")
                    }
                }
            }
        }
    }
}

private extension Bundle {
    var version: String {
        let read = { (key: String) in self.object(forInfoDictionaryKey: key) as? String ?? "" }
        return "\(read("CFBundleShortVersionString")) (\(read("CFBundleVersion")))"
    }
}
