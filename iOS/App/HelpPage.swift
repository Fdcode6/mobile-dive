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
    @Environment(\.openURL) private var openURL

    var body: some View {
        FlightPage(title: "使用说明", embedded: embedded, close: close) {
            FlightSection(title: "快速开始") {
                HelpStep(number: 1, title: "一键开启", words: "在应用内点“开始语音操控”，或直接从控制中心、机身操作按钮原地静默开启屏幕共享。")
                HelpStep(number: 2, title: "自然说话", words: "喊唤醒词（如“小白”）后说出需求，支持中间换气停顿与中英混说，AI 会看屏自动执行。")
                HelpStep(number: 3, title: "随时接管", words: "执行中喊“小白停”立刻刹停，喊“小白，点下面那个”可中途补充指引；长按灵动岛可暂停或结束。")
            }
            FlightSection(title: "快捷启动与技巧") {
                HelpTopic(title: "控制中心原地启停（推荐）", icon: "switch.2", hue: .mint,
                    words: "下拉系统控制中心 → 点左上角“+” → 添加控制 → 搜“小白助手”。以后在任意 App 里下拉点一下就能原地开启或挂断，不切走当前画面。")
                HelpTopic(title: "操作按钮 / 轻点背面 / Siri", icon: "command", hue: .sky,
                    words: "可在系统“设置 → 操作按钮 → 快捷指令”选择小白助手一键启停；也可在“快捷指令”新建一条“启动或结束小白助手”，绑定到“设置 → 辅助功能 → 触控 → 轻点背面”，敲两下手机背面即可唤起。")
                Button {
                    if let url = URL(string: "shortcuts://") { openURL(url) }
                } label: {
                    FlightRow(title: "打开系统「快捷指令」", note: "前往配置轻点背面或自定义 Siri 口令", icon: "arrow.up.forward.app", hue: .sky) {
                        RowArrow(leaves: true)
                    }
                }
                .buttonStyle(RowButton())
                .accessibilityIdentifier("flight.shortcuts")
                HelpTopic(title: "三级智能调度与实时账单", icon: "yensign.circle", hue: .lilac,
                    words: "默认开启“智能自动调度”：日常任务由 DeepSeek V4.1 Flash 极速完成，遇到跨 App 复杂指令或点偏卡壳时自动升档至 Doubao-Seed 2.2 Turbo / 2.1 Pro。每轮气泡底部直接展示真实花费，点击可查看逐步计费小票。")
                HelpTopic(title: "本地通道与蜂窝网络", icon: "lock.shield.fill", hue: .rose,
                    words: "操控期间本地通道会临时接管 VPN，结束后自动恢复。纯蜂窝数据下若首次建连受阻，开关一次飞行模式即可恢复。")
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
