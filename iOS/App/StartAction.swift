import AppIntents
import Foundation
import Observation

/// 快捷指令 / 操作按钮 / Siri / 轻点背面一键触发：已完成首次配置时直接在当前应用后台原地启动或挂断，未完成配置时自动拉起主界面。
/// 保留结构体名 StartSkydive，兼容已有快捷指令。
struct StartSkydive: AppIntent {
    static let title: LocalizedStringResource = "启动或结束小白助手"
    static let description = IntentDescription("在当前应用内原地启动语音操控；通话中再次触发则结束共享。")
    /// 平时在后台原地启停，仅在未完成首次配置时动态切到前台引导设置。
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        guard try await !ControlHost.toggle() else { return .result() }
        if systemContext.currentMode.canContinueInForeground {
            try await continueInForeground(alwaysConfirm: false)
        }
        CallRequest.shared.ask()
        return .result()
    }
}

#if os(iOS)
// 与控制中心一致的后台录音、语音播报及灵动岛实时活动权限声明。
extension StartSkydive: AudioRecordingIntent, AudioPlaybackIntent, LiveActivityIntent {}
#endif

/// 快捷指令 / Siri 后台静默暂停或恢复小白助手（不切走当前 App，不中断屏幕共享）。
struct TogglePauseXiaobai: AppIntent {
    static let title: LocalizedStringResource = "暂停或继续小白助手"
    static let description = IntentDescription("在后台暂停或恢复小白助手语音操控，保持屏幕共享不断开。")
    static var supportedModes: IntentModes { .background }

    func perform() async throws -> some IntentResult {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName("com.fight.mobiledive.togglePause" as CFString),
            nil,
            nil,
            true
        )
        return .result()
    }
}

struct DiveShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartSkydive(),
            phrases: [
                "启动 \(.applicationName)",
                "打开 \(.applicationName)",
                "用 \(.applicationName) 操控手机",
                "结束 \(.applicationName)",
            ],
            shortTitle: "启动小白助手",
            systemImageName: "mic.fill"
        )
        AppShortcut(
            intent: TogglePauseXiaobai(),
            phrases: [
                "暂停 \(.applicationName)",
                "继续 \(.applicationName)",
            ],
            shortTitle: "暂停或继续",
            systemImageName: "pause.circle.fill"
        )
    }
    static let shortcutTileColor: ShortcutTileColor = .blue
}

/// 承接快捷指令、Siri 或控制中心按钮触发的启动请求（App 刚冷启动时也能可靠送达）。
@MainActor @Observable final class CallRequest {
    enum Action { case toggle, start }
    static let shared = CallRequest()
    private(set) var asked: ContinuousClock.Instant?
    private var action: Action = .toggle
    func ask(_ action: Action = .toggle) {
        self.action = action
        asked = .now
    }
    /// 每次触发只消费一次，忽略超过 10 秒的旧请求。
    func take() -> Action? {
        defer { asked = nil }
        guard let asked, .now - asked < .seconds(10) else { return nil }
        return action
    }
}
