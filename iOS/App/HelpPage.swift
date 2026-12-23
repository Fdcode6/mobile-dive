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
    let close: () -> Void
    var body: some View {
        FlightPage(title: "使用说明", close: close) {
            FlightSection(title: "三步上手") {
                HelpStep(number: 1, title: "开始共享", words: "点击“开始语音操控”，在系统共享面板打开麦克风、选择“共享整个屏幕”，再轻点面板外空白处即可继续。")
                HelpStep(number: 2, title: "开口吩咐", words: "回到主屏幕听到“好了，请说”后直接说出需求。AI 会实时看屏并自动打开 App、点击、滑动和输入中文。")
                HelpStep(number: 3, title: "暂停或结束", words: "灵动岛会实时显示“聆听 / 思考 / 点击 / 暂停”。长按灵动岛或下拉通知中心即可暂停、继续或结束共享；2 分钟无指令会自动暂停待机，30 分钟自动结束。")
            }
            FlightSection(title: "可以试试这样说") {
                ForEach(Suggestion.all) { idea in
                    FlightRow(title: "“\(idea.words)”", icon: idea.icon, hue: idea.hue)
                }
            }
            FlightSection(title: "使用须知") {
                HelpTopic(title: "灵动岛与暂停控制", icon: "circle.inset.filled", hue: .sky,
                    words: "通话期间灵动岛会用彩色汉字实时提示当前动作。长按灵动岛可展开查看你说的话与 AI 回复，并直接点击“暂停 / 继续”或“结束共享”，暂停时不消耗语音和模型额度，也无需重新共享屏幕。")
                HelpTopic(title: "外放打断与回声过滤", icon: "waveform", hue: .rose,
                    words: "默认开启播报时保持收音和回声过滤。AI 说话时如果你喊“停下 / 等一下 / 不对”或直接下新指令，会立刻打断当前播报。如果在极吵环境下容易误触发，可在“设置 → 语音”中关闭“播报时保持收音”。")
                HelpTopic(title: "火山引擎与数据说明", icon: "eye.fill", hue: .lilac,
                    words: "通话期间，屏幕截图会发送给火山方舟（豆包视觉模型）用于理解界面，麦克风语音通过豆包流式语音识别 2.0 转文字并由 Vivi 2.0 播报。暂停或结束共享后立即停止上传，操作敏感信息时请先暂停。")
                HelpTopic(title: "本机配对与开发者模式", icon: "link", hue: .mint,
                    words: "连接可信 Wi-Fi 后点击“配对本机”并允许本地网络权限，然后在系统“设置 → 隐私与安全性 → 开发者模式”中选择 Mobile Dive 完成信任。如刚开启开发者模式并重启手机，解锁确认后重新配对一次即可。")
                HelpTopic(title: "本地 VPN 与你自己的 VPN", icon: "lock.shield.fill", hue: .sky,
                    words: "iOS 同一时间只能运行一个 VPN，通话期间 Mobile Dive Local 会临时接管，结束后自动关闭。如果你平时使用 Clash / sing-box / Surge 等工具，可配置将 10.7.0.1 路由回本机实现共存。")
                HelpTopic(title: "蜂窝网络下使用", icon: "cellularbars", hue: .mint,
                    words: "iOS 仅在纯蜂窝网络下不会开放本地控制通道。若提示切换网络，打开控制中心开启飞行模式片刻再关闭即可建立连接，建立后蜂窝网络下照常使用。")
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
