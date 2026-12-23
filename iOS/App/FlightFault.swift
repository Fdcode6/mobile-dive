import Foundation

/// 纯蜂窝网络 / 飞行模式两步衔接引导状态。
enum NetworkPrompt: Equatable {
    case none
    case turnOffAirplaneFirst
    case turnOnAirplane
    case turnOffAirplane
}

/// 面向用户的故障码与中文排查步骤（故障码 MD-xx 保持稳定不变）。
struct FlightFault: Error, Equatable, Sendable {
    enum Fix: Equatable, Sendable { case retry, pair, prepare, appSettings, signIn, none }
    let code: Int
    let title: String
    let message: String
    var steps: [String] = []
    var fix: Fix = .retry
    var trace: String? = nil

    var label: String { "MD-\(code)" }
    var passes: Bool { [21, 22, 31, 35, 36, 37, 39, 42, 44, 45, 46, 49, 51, 60, 61, 64].contains(code) }
    var awaitsReturn: Bool { [38, 40, 41, 52, 61].contains(code) }
    func traced(_ text: String) -> Self {
        var copy = self
        copy.trace = text
        return copy
    }
    static func == (a: Self, b: Self) -> Bool { a.code == b.code }
}
extension FlightFault: LocalizedError { var errorDescription: String? { message } }

extension FlightFault {
    // MARK: 10–19 配对
    static let localNetwork = Self(code: 10, title: "请允许本地网络权限",
        message: "iOS 阻止了 Mobile Dive 发现本机。",
        steps: ["点击“打开系统设置”并开启“本地网络”。",
                "如未看到该项，请前往系统“设置 → 隐私与安全性 → 本地网络”开启 Mobile Dive。",
                "返回后重试。"], fix: .appSettings)
    static let pairWiFi = Self(code: 11, title: "请先连接 Wi-Fi 配对",
        message: "iOS 仅支持在 Wi-Fi 下配对（无需外网也可）。",
        steps: ["关闭飞行模式并连接可信 Wi-Fi。",
                "如附近没有 Wi-Fi，可连接另一部手机的热点。",
                "点击“重新配对”。"], fix: .pair)
    static let pairTimeout = Self(code: 12, title: "配对已超时",
        message: "等待超时前系统未收到配对确认。",
        steps: ["点击“重新配对”，然后立刻打开“设置 → 隐私与安全性 → 开发者模式”。",
                "如果没看到开发者模式，等待约 10 秒后从后台划掉系统设置重新打开。",
                "若开发者模式未开启，先开启并重启解锁，再重新配对。",
                "选择 Mobile Dive 并同意配对。"], fix: .pair)
    static let pairDeclined = Self(code: 13, title: "配对未完成",
        message: "系统建立了连接，但未完成配对确认。",
        steps: ["点击“重新配对”，并在开发者模式中选择 Mobile Dive。",
                "若连续两次失败，请重启 iPhone。"], fix: .pair)
    static let pairLocked = Self(code: 14, title: "请保持屏幕解锁",
        message: "配对完成前手机锁屏了。",
        steps: ["解锁 iPhone 后点击“重新配对”。"], fix: .pair)
    static let pairSaved = Self(code: 15, title: "请重新配对本机",
        message: "无法读取已保存的本机配对信息。",
        steps: ["解锁 iPhone 后点击“重新配对”。"], fix: .pair)
    static let pairSetup = Self(code: 16, title: "无法启动配对服务",
        message: "Mobile Dive 未能打开本地配对服务。",
        steps: ["从后台划掉 Mobile Dive 后重新打开。",
                "点击“重新配对”，若仍失败请重启 iPhone。"], fix: .pair)

    // MARK: 20–29 本地 VPN
    static let vpnPermission = Self(code: 20, title: "请允许添加本地 VPN",
        message: "需要你的授权添加 Mobile Dive Local，它仅用于本机内部回环控制。",
        steps: ["点击“重试”，选择“允许”并输入锁屏密码。",
                "受监管的公司/学校设备可能会限制添加 VPN。"])
    static let vpnStart = Self(code: 21, title: "本地 VPN 启动失败",
        message: "其他 VPN 或按需连接规则可能占用了网络通道。",
        steps: ["前往“设置 → 通用 → VPN 与设备管理”断开其他 VPN。",
                "关闭其他 VPN 的“按需连接”开关。",
                "返回点击“重试”。"])
    static let vpnLost = Self(code: 22, title: "本地 VPN 已断开",
        message: "使用期间 Mobile Dive Local 被关闭，通常是其他 VPN 自动重连所致。",
        steps: ["暂时关闭其他 VPN 的“按需连接”或先断开它。",
                "点击“重试”。"])
    static let vpnStop = Self(code: 23, title: "请手动关闭本地 VPN",
        message: "无法确认 Mobile Dive Local 已完全断开。",
        steps: ["前往“设置 → 通用 → VPN 与设备管理 → VPN”关闭 Mobile Dive Local。",
                "返回后重试。"])

    // MARK: 30–39 控制通道
    static let cellular = Self(code: 30, title: "纯蜂窝网络下需先切换一次",
        message: "iOS 在仅使用蜂窝数据时不开放新建控制连接。",
        steps: ["连接 Wi-Fi，或在控制中心打开飞行模式。",
                "点击“重试”等待连接建立。",
                "按提示恢复蜂窝网络后，通话会继续正常工作。"])
    static let notFound = Self(code: 31, title: "系统控制服务未运行",
        message: "iOS 当前未在本机提供开发者控制服务。",
        steps: ["确认“设置 → 隐私与安全性 → 开发者模式”已开启。",
                "连接到 Wi-Fi。",
                "重启 iPhone 并解锁后重试（重启会拉起系统服务）。"])
    static let occupied = Self(code: 32, title: "其他 VPN 占用了控制地址",
        message: "有其他网络工具拦截了 Mobile Dive 访问本机的回环地址。",
        steps: ["先断开其他 VPN、代理或去广告工具。",
                "点击“重试”；若仍不行请重启 iPhone。"])
    static let pairingRejected = Self(code: 33, title: "请重新配对本机",
        message: "iOS 不再信任当前配对（修改密码、还原或移除信任后会出现）。",
        steps: ["连接 Wi-Fi 后点击“重新配对”。",
                "在“设置 → 隐私与安全性 → 开发者模式”中选择 Mobile Dive。"], fix: .pair)
    static let identity = Self(code: 34, title: "设备身份不匹配",
        message: "响应的设备不是此前配对的本机，已中止操作。",
        steps: ["断开其他 VPN 后重试。",
                "如果换机或恢复过备份，请重新配对。"], fix: .pair)
    static let verification = Self(code: 35, title: "配对校验超时",
        message: "系统响应后未完成配对校验。",
        steps: ["保持手机解锁并点击“重试”。",
                "连续失败两次请重启 iPhone。",
                "仍不行可在设置里选择“重新配对”。"])
    static let tunnel = Self(code: 36, title: "控制连接建立超时",
        message: "系统已识别本机，但未能完成加密控制通道连接。",
        steps: ["重启 iPhone 并解锁后重试。",
                "断开其他 VPN。",
                "仍不行请在设置里“重新配对”。"])
    static let services = Self(code: 37, title: "控制服务未响应",
        message: "加密通道已通，但系统未返回控制服务列表。",
        steps: ["等待几秒后点击“重试”。", "连续失败两次请重启 iPhone。"])
    static let locked = Self(code: 38, title: "请先解锁 iPhone",
        message: "iOS 仅在屏幕解锁状态下开放控制通道。",
        steps: ["解锁 iPhone 后点击“重试”。"])
    static let internalProblem = Self(code: 39, title: "应用内部启动异常",
        message: "无法在应用内初始化本地连接。",
        steps: ["从后台划掉 Mobile Dive 后重新打开。",
                "若反复出现可点“详情”查看报告。"])

    // MARK: 40–59 开发者支持组件
    static let developerMode = Self(code: 40, title: "请开启开发者模式",
        message: "iOS 仅在开启开发者模式后允许本机触控控制。",
        steps: ["前往“设置 → 隐私与安全性 → 开发者模式”并开启。",
                "按提示重启、解锁、确认开启并输入密码。",
                "返回后点击“重试”。"])
    static let supportWiFi = Self(code: 41, title: "请连接 Wi-Fi",
        message: "初始化需要通过 Wi-Fi 下载约 20.5 MB 组件，完成后即可使用蜂窝网络。",
        steps: ["连接可上网的 Wi-Fi。", "点击“重试”。"], fix: .prepare)
    static let download = Self(code: 42, title: "组件下载未完成",
        message: "未能下载完整的 Apple 控制组件，已下载部分会保留。",
        steps: ["确认当前 Wi-Fi 网络畅通。",
                "如网络受限，可先开启你自己的代理/VPN 后再点“重试”。"],
        fix: .prepare)
    static let storage = Self(code: 43, title: "存储空间不足",
        message: "保存组件需要约 60 MB 可用空间。",
        steps: ["前往“设置 → 通用 → iPhone 储存空间”清理空间。", "点击“重试”。"], fix: .prepare)
    static let integrity = Self(code: 44, title: "组件校验未通过",
        message: "下载的文件与预期不符，已放弃安装。",
        steps: ["点击“重试”重新下载。", "如反复失败请更换网络。"], fix: .prepare)
    static let request = Self(code: 45, title: "未获取到系统签名请求",
        message: "请求 Apple 授权前本机中断了响应。",
        steps: ["保持屏幕解锁并点击“重试”。", "若连续失败两次请重启 iPhone。"], fix: .prepare)
    static let apple = Self(code: 46, title: "无法连接 Apple 签名服务",
        message: "安装组件需经 Apple 签名服务器验证，但当前无法连接。",
        steps: ["确认 Wi-Fi 可正常联网。",
                "关闭可能拦截 gs.apple.com 的 DNS 或内容过滤。",
                "点击“重试”。"], fix: .prepare)
    static let denied = Self(code: 47, title: "Apple 未批准当前版本",
        message: "Apple 签名服务器拒绝了该版本控制组件。",
        steps: ["请更新 Mobile Dive 到最新版本。",
                "如正在使用 iOS 测试版，需等待新版兼容。"], fix: .prepare)
    static let install = Self(code: 48, title: "控制组件未完成安装",
        message: "Apple 已通过签名，但系统未确认安装完成。",
        steps: ["点击“重试”检查当前安装状态。", "若仍未就绪，请重启 iPhone 后再检查。"])
    static let settling = Self(code: 49, title: "系统正在启动服务",
        message: "组件已安装，系统还在拉起控制服务。",
        steps: ["等待约 30 秒后点击“重试”。", "如仍未好请重启 iPhone。"])
    static let existing = Self(code: 50, title: "请重启 iPhone",
        message: "控制组件已存在，但系统控制服务未运行。",
        steps: ["重启 iPhone 并解锁。", "返回点击“重试”。"])
    static let inventory = Self(code: 51, title: "无法查询组件状态",
        message: "系统未返回已安装组件信息。",
        steps: ["保持解锁并连接 Wi-Fi 后点击“重试”。", "若连续失败两次请重启 iPhone。"])
    static let paused = Self(code: 52, title: "初始化已暂停",
        message: "初始化完成前应用切到了后台。",
        steps: ["保持 Mobile Dive 在前台并点击“重试”（已下载文件会保留）。"], fix: .prepare)

    // MARK: 60–69 屏幕与输入
    static let foreground = Self(code: 60, title: "系统未返回前台状态",
        message: "控制通道已连接，但无法读取当前前台 App（同一时间仅支持一个调试端连接）。",
        steps: ["拔掉数据线，或关闭 Mac 上的 Xcode / 调试工具。",
                "关闭其他控制本机的应用。",
                "如仍报错请重启 iPhone。"])
    static let panelOpen = Self(code: 61, title: "请返回 Mobile Dive",
        message: "系统弹窗长时间停留，导致启动中止。",
        steps: ["关闭弹窗并保持 Mobile Dive 在前台，然后点击“重试”。"])
    static let networkChange = Self(code: 62, title: "等待网络切换超时",
        message: "未能及时检测到飞行模式或蜂窝网络状态变化。",
        steps: ["如需使用流量请重新打开蜂窝数据。", "准备好后点击“重试”。"])
    static let home = Self(code: 63, title: "未能返回主屏幕",
        message: "无法确认已切回桌面开始操控。",
        steps: ["保持手机解锁并竖屏持握，然后重试。"])
    static let setupTimeout = Self(code: 64, title: "准备耗时过长",
        message: "已自动停止以免本地 VPN 一直占用。",
        steps: ["点击“重试”。", "如反复超时请重启 iPhone。"])

    static let restoreCellular = Self(code: 65, title: "请重新开启蜂窝数据",
        message: "离线状态下流程已停止。",
        steps: [restoreStep], fix: .retry)
    static let restoreStep = "请在控制中心关闭飞行模式，或重新打开蜂窝数据。"

    // MARK: 70–79 会话
    static func session(_ message: String) -> Self {
        Self(code: 70, title: "会话已结束", message: message)
    }
    static let microphone = Self(code: 71, title: "麦克风已关闭",
        message: "未开启麦克风权限，无法听取你的语音指令。",
        steps: ["点击“打开系统设置”并允许访问麦克风。"], fix: .appSettings)
    static let noMedia = Self(code: 72, title: "未收到屏幕或麦克风数据",
        message: "屏幕画面或麦克风音频已中断。",
        steps: ["重新开始，确认已开启麦克风并选择“共享整个屏幕”。",
                "检查网络连接是否正常。"])
    static func service(_ message: String, by name: String = "火山引擎") -> Self {
        Self(code: 73, title: "无法连接\(name)", message: message,
             steps: ["请检查网络连接后重试。",
                     "如平时开了其他 VPN，临时本地 VPN 可能会接管连接。"])
    }
    static func account(_ message: String, at name: String = "火山引擎") -> Self {
        Self(code: 74, title: "\(name)需要检查", message: message, fix: .signIn)
    }
    static func refused(_ trouble: ServiceTrouble) -> Self {
        let message: String, steps: [String]
        switch trouble.kind {
        case .usage:
            message = "当前账号额度已达上限。"
            steps = ["请检查余额或配额后重试。"]
        case .access:
            return Self(code: 76, title: "当前账号无访问权限",
                message: "服务端拒绝了该账号或密钥的访问请求。",
                steps: ["请检查 API Key 权限与模型开通状态后重试。"]).traced(trouble.note)
        case .setup:
            message = "服务端未接受当前通话参数。"
            steps = ["点击“重试”，或点“详情”查看诊断报告。"]
        case .expired:
            message = "本次通话已达到最长时长。"
            steps = ["点击“重试”重新开始即可。"]
        case .backlog, .unacknowledged, .rejected, .other:
            message = "服务端返回异常，本机配置正常。"
            steps = ["点击“重试”。", "如反复出现请点“详情”查看报告。"]
        }
        return Self(code: 75, title: "通话已中止", message: message, steps: steps).traced(trouble.note)
    }

    static func declined(_ status: Int, _ reply: Data) -> Self {
        let event = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
        guard !(500...599).contains(status) else {
            return Self.service("服务端暂时不可用，请稍后重试。").traced("HTTP \(status)")
        }
        let trouble = ServiceTrouble(event, status: status)
        return Self.refused(trouble).traced("HTTP \(status) \(trouble.note)")
    }

    static let guide = URL(string: "https://github.com/Fdcode6/mobile-dive")!
    var link: URL { Self.guide }

    static let all: [Self] = [.localNetwork, .pairWiFi, .pairTimeout, .pairDeclined, .pairLocked, .pairSaved, .pairSetup,
        .vpnPermission, .vpnStart, .vpnLost, .vpnStop,
        .cellular, .notFound, .occupied, .pairingRejected, .identity, .verification, .tunnel, .services, .locked, .internalProblem,
        .developerMode, .supportWiFi, .download, .storage, .integrity, .request, .apple, .denied, .install, .settling, .existing, .inventory, .paused,
        .foreground, .panelOpen, .networkChange, .home, .setupTimeout, .restoreCellular,
        .session("已结束。"), .microphone, .noMedia, .service("不可用。"), .account("已过期。"),
        .refused(ServiceTrouble([:])), .refused(ServiceTrouble([:], status: 403))]
}

struct ServiceTrouble: Equatable, Sendable {
    enum Kind: String, Sendable {
        case backlog, unacknowledged, rejected, usage, access, expired, setup, other
    }
    let kind: Kind
    let code: String

    init(_ event: [String: Any], status: Int? = nil) {
        let body = event["error"] as? [String: Any]
        func field(_ name: String) -> String { body?[name] as? String ?? event[name] as? String ?? "" }
        let named = [field("code"), body?["type"] as? String ?? ""].first { !$0.isEmpty } ?? ""
        let plain = !named.isEmpty && named.utf8.count <= 40 &&
            named.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
        code = plain ? named : "unnamed"
        let text = (event["error"] as? String ?? field("message")).lowercased()
        func says(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if let status {
            kind = [401, 403].contains(status) ? .access : status == 429 ? .usage : .setup
            return
        }
        switch code {
        case "usage_limit_reached", "insufficient_quota": kind = .usage
        case "session_expired": kind = .expired
        case "invalid_session": kind = .setup
        case "forbidden", "unauthorized", "access_denied", "permission_denied", "not_entitled": kind = .access
        default:
            if says("awaiting results") { kind = .backlog }
            else if says("outstanding input") { kind = .unacknowledged }
            else if says("computer-profile event") { kind = .rejected }
            else if says("not entitled", "access denied", "permission denied", "not have access") { kind = .access }
            else { kind = .other }
        }
    }
    var note: String { "\(code) \(kind.rawValue)" }
    var ends: Bool { kind == .usage || kind == .expired }
}

struct FlightFinding: Equatable, Sendable {
    var last = FlightAttempt.at(.dial, .timeout)
    var cellularOnly = false
    var searched = false
    var answeredForAll = false
    var localNetworkDenied = false
    var developerMode: Bool? = nil
}

extension FlightFault {
    static func opening(_ finding: FlightFinding) -> Self {
        let opening = finding.last.opening
        if finding.developerMode == false || opening == .developerMode { return .developerMode }
        switch opening {
        case .pairing: return .pairingRejected
        case .identity: return .identity
        case .locked: return .locked
        case .verification: return .verification
        case .listener, .transport: return .tunnel
        case .discovery: return .services
        case .refused, .unreachable, .timeout, .silent:
            if finding.cellularOnly { return .cellular }
            if finding.answeredForAll { return .occupied }
            if finding.localNetworkDenied && !finding.searched { return .localNetwork }
            return .notFound
        case .developerMode: return .developerMode
        case .ready, .local, .stopped: return .internalProblem
        }
    }
}
