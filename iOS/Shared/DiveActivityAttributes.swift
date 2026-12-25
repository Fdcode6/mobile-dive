import ActivityKit
import AppIntents
import Foundation

/// 主 App 与灵动岛 Widget Extension 共享的实时活动数据结构。
struct DiveActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Mode: String, Codable, Hashable {
            case listening
            case working
            case paused
        }

        var mode: Mode
        /// 灵动岛收起态右侧短词（2~4 字），如“聆听 / 思考 / 点击 / 暂停”。
        var compactLabel: String
        /// 长按展开态顶部状态说明，如“第 2 步思考中…”。
        var detailState: String
        /// 用户最新说的话。
        var heard: String
        /// AI 最新回复。
        var reply: String
    }

    var startedAt: Date
}

enum DiveControlSignal {
    static let togglePause = "com.fight.mobiledive.togglePause" as CFString
    static let stopSession = "com.fight.mobiledive.stopSession" as CFString
    static let startOrStop = "com.fight.mobiledive.startOrStop" as CFString

    @MainActor static var onStartOrStopRequested: (() -> Void)?

    static func post(_ name: CFString) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(name), nil, nil, true)
    }
}

/// 控制中心 / 锁屏按钮专用：一键拉起主 App 并启动（或结束）小白助手语音操控。
struct OpenXiaobaiControlIntent: AppIntent {
    static var title: LocalizedStringResource = "启动或结束小白助手"
    static var description = IntentDescription("从控制中心或锁屏一键启动小白助手；通话中再次点击则结束。")
    static var openAppWhenRun: Bool = true
    static var isDiscoverable: Bool = false

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            DiveControlSignal.onStartOrStopRequested?()
        }
        DiveControlSignal.post(DiveControlSignal.startOrStop)
        return .result()
    }
}

/// 灵动岛展开面板里的「暂停 / 继续」按钮（直达主进程后台生效，避免跨进程通知丢失）。
struct TogglePauseDiveIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "暂停或继续小白助手"
    static var openAppWhenRun: Bool = false
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    static var isDiscoverable: Bool = false

    @MainActor func perform() async throws -> some IntentResult {
        #if !DIVE_CONTROL_EXTENSION
        ControlHost.live.togglePause()
        #else
        DiveControlSignal.post(DiveControlSignal.togglePause)
        #endif
        return .result()
    }
}

/// 灵动岛展开面板里的「结束共享」按钮（直达主进程立即停止并同步控制中心图标）。
struct StopDiveIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "结束小白助手共享"
    static var openAppWhenRun: Bool = false
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    static var isDiscoverable: Bool = false

    @MainActor func perform() async throws -> some IntentResult {
        #if !DIVE_CONTROL_EXTENSION
        ControlHost.live.stop()
        #else
        DiveControlSignal.post(DiveControlSignal.stopSession)
        #endif
        return .result()
    }
}
