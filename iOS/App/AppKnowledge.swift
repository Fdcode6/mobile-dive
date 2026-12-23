import Foundation

/// 用户在设置页填写的个人偏好与常用信息（纯本地保存，按需在任务开局注入）。
enum UserMemory {
    static let storageKey = "xiaobai.userMemory"
    static let maxCharacters = 600

    static var text: String {
        get { UserDefaults.standard.string(forKey: storageKey) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(String(trimmed.prefix(maxCharacters)), forKey: storageKey)
        }
    }

    static func formattedBlock(_ raw: String? = nil) -> String? {
        let value = (raw ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let clipped = String(value.prefix(maxCharacters))
        return "【用户偏好记忆（若与当前口头指令冲突，以当前指令为准）】\n\(clipped)"
    }
}

/// 内置高频中文 iOS App 与系统界面速查手册（按需动态注入，保持系统提示词静态可缓存）。
enum AppKnowledge {
    struct Guide: Equatable, Sendable {
        let id: String
        let display: String
        /// 精确名称/强关键词（高权重）。
        let strongKeywords: [String]
        /// 泛化意图词（低权重，仅在无精确匹配时兜底）。
        let weakKeywords: [String]
        let content: String
    }

    static let guides: [Guide] = [
        Guide(
            id: "wechat",
            display: "微信",
            strongKeywords: ["微信", "wechat", "weixin", "朋友圈", "公众号", "小程序"],
            weakKeywords: [],
            content: """
            底部标签通常为：微信、通讯录、发现、我；顶部有搜索栏（可同时搜联系人/群聊/聊天记录/小程序/公众号）和右上角「+」。
            发送消息：先确认聊天页顶部标题是否为目标联系人/群名（区分昵称、备注与相似头像），点底部输入框粘贴后确认文字已上屏，再点发送。
            发朋友圈：底部「发现 → 朋友圈」，右上角相机选图，长按相机可发纯文字。
            """
        ),
        Guide(
            id: "telegram",
            display: "Telegram",
            strongKeywords: ["telegram", "电报", "tg", "纸飞机"],
            weakKeywords: [],
            content: """
            底部标签通常为：联系人、通话、对话(Chats)、设置；对话列表顶部下拉可露出搜索框，按联系人/群组/频道名搜比往下翻更快。
            频道与群组底部为最新消息，展开大屏可能是左右分栏（左侧对话列表、右侧消息正文），滑动时务必在对应侧传 x 坐标。
            """
        ),
        Guide(
            id: "qq",
            display: "QQ",
            strongKeywords: ["手机qq", "打开qq", "在qq", "qq消息", "qq群", "腾讯qq"],
            weakKeywords: ["qq"],
            content: """
            底部标签通常为：消息、频道、联系人、动态；消息页顶部有搜索框，直接搜联系人或群名最快。
            注意区分「QQ」和「QQ邮箱」，任务明确提到邮件/邮箱时不要误开 QQ。
            """
        ),
        Guide(
            id: "wecom",
            display: "企业微信",
            strongKeywords: ["企业微信", "企微", "wecom", "wxwork"],
            weakKeywords: [],
            content: """
            底部标签通常为：消息、邮件/文档、工作台、通讯录；顶部搜索栏可直接搜同事、外部群或聊天记录。
            发消息前先核对顶部群名或同事姓名，避免发错内部群/外部客户群。
            """
        ),
        Guide(
            id: "feishu",
            display: "飞书",
            strongKeywords: ["飞书", "feishu", "lark"],
            weakKeywords: [],
            content: """
            底部标签通常为：消息、日历、工作台、云文档、通讯录；顶部搜索框可统一搜人、群聊和文档。
            长消息和文档内容可直接在右侧或正文区上下滑动阅读。
            """
        ),
        Guide(
            id: "qqmail",
            display: "QQ邮箱",
            strongKeywords: ["qq邮箱", "qq 邮箱", "qqmail", "qq mail"],
            weakKeywords: ["邮箱", "邮件", "收件箱"],
            content: """
            没有底部标签栏。首页是文件夹列表（顶部左侧头像进设置、右上角「+」写邮件、下方搜索框、列表含「全部收件箱 / 未读邮件 / 已发送」及各邮箱账号）。
            查看最新邮件：直接在首页点「全部收件箱」或目标邮箱账号进入邮件列表；注意收件箱最顶部可能有一条标着「广告」的推广，不是邮件，汇报时跳过广告。
            判断是否真到列表最顶部：收件箱顶部应能看到顶部标题栏（如「全部收件箱 / 收件箱」）及下方的「搜索框 / 全部·未读·管理」筛选栏，且最上方邮件为最新日期；如果还在列表中间，先确保标题栏可见后优先 tap 左上最顶边（约 x=180, y=18，返回按钮正上方）一键弹回顶部，若无反应再持续 scroll(up, amount="page") 直到顶部栏出现或画面不再上移，不要只翻 1 页就宣称已到顶。
            首页搜索框若点击边缘无反应，请点框内「搜索」文字位置。
            """
        ),
        Guide(
            id: "apple_mail",
            display: "邮件",
            strongKeywords: ["苹果邮件", "apple mail", "系统邮件", "自带邮件"],
            weakKeywords: [],
            content: """
            左上角「邮箱」返回账号/文件夹列表，进入「所有收件箱」查看最新邮件；下拉列表可露出顶部搜索框。
            展开大屏为左右分栏（左邮件列表、右邮件正文），滚动列表请在左侧区域传 scroll.x。
            """
        ),
        Guide(
            id: "notes",
            display: "备忘录",
            strongKeywords: ["备忘录", "便签", "notes"],
            weakKeywords: [],
            content: """
            列表页右下角为新建备忘录按钮，顶部下拉可搜索旧备忘录。
            折叠屏展开时为左右分栏（左列表、右编辑区），输入文字前先点右侧正文区域呼出光标。
            """
        ),
        Guide(
            id: "jd",
            display: "京东",
            strongKeywords: ["京东", "jd", "京喜", "京东商城"],
            weakKeywords: ["自营"],
            content: """
            首页顶部是搜索框，底部标签为：首页、新品/逛、购物车、我的（「我的订单」在「我的」页面内）。
            商品详情页底部栏从左到右通常是：「店铺」「客服」「购物车」「加入购物车」「立即购买」；要问客服直接点左下角「客服」图标。
            注意区分「京东自营」与第三方店铺；加入购物车或下单前核对规格，涉及付款必须先用 confirm 征得用户同意。
            """
        ),
        Guide(
            id: "taobao",
            display: "淘宝",
            strongKeywords: ["淘宝", "天猫", "taobao", "tmall"],
            weakKeywords: [],
            content: """
            首页顶部为搜索栏，底部标签为：首页、逛逛/视频、消息、购物车、我的淘宝（订单/物流在「我的淘宝」中）。
            商品详情页左下角为「店铺」「客服」「收藏」，右下角为「加入购物车」「领券购买/立即购买」；遇到开屏广告或红包弹窗优先点右上角「跳过」或「×」关闭。
            """
        ),
        Guide(
            id: "meituan",
            display: "美团 / 外卖",
            strongKeywords: ["美团", "外卖", "meituan", "点餐", "奶茶", "咖啡"],
            weakKeywords: [],
            content: """
            顶部显示当前收货定位地址与搜索框，底部有首页、外卖/电商、消息、我的（订单在「我的 → 全部订单」）。
            选规格时注意检查杯型/温度/糖度/地址，进入结算付款页前必须调用 confirm 确认，严禁未经确认直接支付。
            """
        ),
        Guide(
            id: "pinduoduo",
            display: "拼多多",
            strongKeywords: ["拼多多", "pdd", "多多"],
            weakKeywords: [],
            content: """
            首页顶部搜索框直接搜商品，底部为：首页、多多视频、大促/直播、聊天、个人中心（订单在个人中心）。
            弹出红包/砍价/签到弹窗时，优先找右上角或底部「×」关闭再继续任务，不要陷入活动页。
            """
        ),
        Guide(
            id: "xiaohongshu",
            display: "小红书",
            strongKeywords: ["小红书", "xhs", "红薯"],
            weakKeywords: [],
            content: """
            首页右上角为放大镜搜索图标，底部标签为：首页、热门/市集、+、消息、我。
            搜攻略/测评时，进入搜索结果后可按顶部「综合 / 最新 / 最热」筛选；看图文笔记可横向左滑翻图，向下滑看正文与评论。
            """
        ),
        Guide(
            id: "douyin",
            display: "抖音",
            strongKeywords: ["抖音", "douyin", "tiktok"],
            weakKeywords: [],
            content: """
            全屏信息流界面：右上角放大镜为搜索，右侧竖排图标依次为头像、点赞、评论、收藏、转发，底部为：首页、朋友、+、消息、我。
            找特定账号或视频直接点右上角搜索，不要在推荐流里无目的上下滑。
            """
        ),
        Guide(
            id: "bilibili",
            display: "哔哩哔哩",
            strongKeywords: ["b站", "哔哩哔哩", "bilibili", "bilibil"],
            weakKeywords: [],
            content: """
            首页顶部为搜索框，底部标签为：首页、动态、+、会员购、我的（历史记录与收藏在「我的」中）。
            找视频或 UP 主优先点顶部搜索框，进视频页后下方可切换「简介 / 评论」。
            """
        ),
        Guide(
            id: "ios_notifications",
            display: "iOS 通知中心",
            strongKeywords: ["通知栏", "通知中心", "清通知", "清理通知", "清空通知", "删通知", "消息通知"],
            weakKeywords: ["通知"],
            content: """
            从屏幕顶部偏左/正中向下拖拉打开通知中心（注意避开右上角，右上角下滑是控制中心）。
            大屏/展开折叠屏的通知卡片居中在横向约 17%~83% 区域；清理单条通知时，在卡片中右部（如 x≈720）按住向左滑（to_x≈280）露出右侧「选项」「清除」按钮，再点「清除」。
            若「通知中心」标题右侧出现「×」圆形按钮，可直接点它再点「清除」一次性清空。
            """
        ),
        Guide(
            id: "ios_settings",
            display: "iOS 系统设置",
            strongKeywords: ["系统设置", "打开设置", "手机设置", "设置里", "蓝牙", "无线局域网", "wifi", "飞行模式", "蜂窝网络", "深色模式", "亮度", "音量", "辅助功能"],
            weakKeywords: ["设置"],
            content: """
            打开「设置」后，在列表区域向下轻滑即可露出顶部搜索框，直接搜索功能名（如蓝牙、飞行模式、通知）比逐级翻菜单快得多。
            折叠屏展开时为左右分栏（左侧一级目录、右侧二级详情），滚动左栏或右栏时务必在 scroll 里传入对应侧的 x 坐标（左侧约 200，右侧约 680）。
            """
        ),
    ]

    /// 每次任务的知识按需注入状态：最多注入 2 份，同一份不重复注入。
    struct Session: Sendable {
        let maxGuides: Int
        private(set) var injectedIDs = Set<String>()

        init(maxGuides: Int = 2) {
            self.maxGuides = max(1, maxGuides)
        }

        /// 开局按用户指令 + 预打开 App 名匹配最相关的速查手册。
        mutating func matchInitial(task: String, preopenedApp: String? = nil) -> String? {
            let combined = [task, preopenedApp ?? ""].joined(separator: " ")
            let picked = AppKnowledge.rankMatches(for: combined, excluding: injectedIDs, limit: maxGuides - injectedIDs.count)
            guard !picked.isEmpty else { return nil }
            picked.forEach { injectedIDs.insert($0.id) }
            return Self.format(picked)
        }

        /// 中途调用 open_app 成功后按需补注该 App 手册（若本任务未注入过且未达上限）。
        mutating func matchOpenedApp(_ appName: String) -> String? {
            guard injectedIDs.count < maxGuides else { return nil }
            let picked = AppKnowledge.rankMatches(for: appName, excluding: injectedIDs, limit: 1)
            guard let first = picked.first else { return nil }
            injectedIDs.insert(first.id)
            return Self.format([first])
        }

        private static func format(_ list: [Guide]) -> String {
            let body = list.map { "[\($0.display)]\n\($0.content)" }.joined(separator: "\n\n")
            return "【App 速查参考（仅供参考，以当前屏幕实际画面为准）】\n\(body)"
        }
    }

    static func rankMatches(for query: String, excluding: Set<String> = [], limit: Int = 2) -> [Guide] {
        guard limit > 0 else { return [] }
        let normalized = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }

        var scored = [(guide: Guide, score: Int)]()
        for guide in guides where !excluding.contains(guide.id) {
            var best = 0
            for kw in guide.strongKeywords where normalized.contains(kw.lowercased()) {
                best = max(best, 100 + kw.count)
            }
            if best == 0 {
                for kw in guide.weakKeywords where normalized.contains(kw.lowercased()) {
                    best = max(best, 20 + kw.count)
                }
            }
            if best > 0 {
                scored.append((guide, best))
            }
        }
        // 如果已有强匹配（>=100），过滤掉纯弱匹配（避免“QQ邮箱”同时把“QQ”也注入）
        if scored.contains(where: { $0.score >= 100 }) {
            scored.removeAll { $0.score < 100 }
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.guide.id < rhs.guide.id
            }
            .prefix(limit)
            .map(\.guide)
    }
}
