import SwiftUI

struct Suggestion: Identifiable {
    let words: String
    let icon: String
    let hue: FlightHue
    var id: String { words }
    static let all = [
        Suggestion(words: "打开京东帮我问客服这款包邮吗", icon: "bag.fill", hue: .rose),
        Suggestion(words: "打开微信给张三发消息说我十分钟后到", icon: "message.fill", hue: .mint),
        Suggestion(words: "打开地图搜一下附近评分高的咖啡店", icon: "map.fill", hue: .sky),
        Suggestion(words: "打开计算器算一下 47 乘以 29", icon: "plus.forwardslash.minus", hue: .lilac),
    ]
}

struct HelpPage: View {
    var embedded: Bool = false
    let close: () -> Void
    var body: some View {
        FlightPage(title: "使用说明", embedded: embedded, close: close) {
            FlightSection(title: "快速开始") {
                HelpStep(number: 1, title: "开启共享", words: "点“开始语音操控”，在系统面板打开麦克风并选择“共享整个屏幕”。")
                HelpStep(number: 2, title: "直接说话", words: "听到“好了，请说”后说出需求，AI 会看屏自动操作并保存对话。")
                HelpStep(number: 3, title: "灵动岛控制", words: "长按灵动岛可暂停、继续或结束；2 分钟无指令自动暂停待机。")
            }
            FlightSection(title: "常见问题") {
                HelpTopic(title: "快捷启动（Siri / 控制中心 / 轻点背面）", icon: "command", hue: .mint,
                    words: "可直接喊“嘿 Siri，启动小白助手”或“暂停小白助手”；下拉控制中心点“+”搜“小白助手”可放一键开关；在“快捷指令 → 所有快捷指令”新建动作并改名，即可自定义任意唤醒词，或绑定到系统“轻点背面”双击唤起。")
                HelpTopic(title: "外放打断", icon: "waveform", hue: .rose,
                    words: "播报时直接说“停下 / 等一下”或下新指令即可打断；噪杂环境可在“设置 → 语音”关闭播报时收音。")
                HelpTopic(title: "数据与隐私", icon: "eye.fill", hue: .lilac,
                    words: "仅通话期间通过你的火山引擎账号进行看屏与语音识别；暂停或结束共享后立刻停止上传。")
                HelpTopic(title: "本地 VPN 与蜂窝网络", icon: "lock.shield.fill", hue: .sky,
                    words: "通话时本地通道会临时接管 VPN，结束后自动关闭。纯蜂窝网络若无法连接，开关一次飞行模式即可。")
            }
        }
    }
}

private struct HelpStep: View {
    let number: Int
    let title: LocalizedStringKey
    let words: LocalizedStringKey
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)").font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                .frame(width: 34, height: 34).background(FlightPalette.ink, in: Circle()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(words).font(.subheadline).foregroundStyle(FlightPalette.detail).lineSpacing(2)
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 15).padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }
}

private struct HelpTopic: View {
    let title: LocalizedStringKey
    let icon: String
    let hue: FlightHue
    let words: LocalizedStringKey
    var body: some View {
        DisclosureGroup { Text(words) } label: { FlightRow(title: title, icon: icon, hue: hue) }
            .disclosureGroupStyle(FlightDisclosure())
    }
}
