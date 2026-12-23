import ActivityKit
import Foundation

/// 管理 Mobile Dive 的灵动岛 / 锁屏实时活动（ActivityKit），并接收灵动岛按钮指令。
@MainActor final class LiveIsland {
    private static weak var current: LiveIsland?
    private static var observersInstalled = false

    var onTogglePause: (() -> Void)?
    var onStop: (() -> Void)?

    private var activity: Activity<DiveActivityAttributes>?
    private var observation: Task<Void, Never>?
    private var state = DiveActivityAttributes.ContentState(
        mode: .listening,
        compactLabel: "聆听",
        detailState: "正在聆听 · 小白助手",
        heard: "等待开口…",
        reply: "准备就绪"
    )
    private var lastPush = 0.0
    private var pendingPush: Task<Void, Never>?

    init() {
        Self.current = self
        Self.installDarwinObserversIfNeeded()
    }

    /// 必须在 App 处于前台（`.active`）时调用，否则 iOS 会拒绝启动实时活动。
    func start() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        pendingPush?.cancel()
        pendingPush = nil
        state = DiveActivityAttributes.ContentState(
            mode: .listening,
            compactLabel: "聆听",
            detailState: "正在聆听 · 小白助手",
            heard: "等待开口…",
            reply: "准备就绪"
        )
        let initial = state
        let oldActivities = Activity<DiveActivityAttributes>.activities
        if !oldActivities.isEmpty {
            Task {
                for old in oldActivities {
                    await old.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
        let attributes = DiveActivityAttributes(startedAt: Date())
        let content = ActivityContent(state: initial, staleDate: nil)
        activity = try? Activity.request(attributes: attributes, content: content, pushType: nil)
        lastPush = ProcessInfo.processInfo.systemUptime
    }

    /// 控制中心后台发起通话时，通过 LiveActivityIntent 权限启动灵动岛，并监听用户手动划掉事件。
    func startFromControl(onDismiss: @escaping @MainActor () -> Void) throws {
        pendingPush?.cancel()
        pendingPush = nil
        observation?.cancel()
        observation = nil
        state = DiveActivityAttributes.ContentState(
            mode: .working,
            compactLabel: "连接",
            detailState: "连接中 · 小白助手",
            heard: "控制中心已触发",
            reply: "正在连接通道…"
        )
        let oldActivities = Activity<DiveActivityAttributes>.activities
        if !oldActivities.isEmpty {
            Task {
                for old in oldActivities {
                    await old.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
        let attributes = DiveActivityAttributes(startedAt: Date())
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(90))
        let created = try Activity.request(attributes: attributes, content: content, pushType: nil)
        activity = created
        lastPush = ProcessInfo.processInfo.systemUptime
        observation = Task { [weak self] in
            for await status in created.activityStateUpdates {
                guard !Task.isCancelled, self?.activity?.id == created.id else { return }
                if status == .dismissed || status == .ended {
                    onDismiss()
                    return
                }
            }
        }
    }

    func markConnected() {
        state = DiveActivityAttributes.ContentState(
            mode: .listening,
            compactLabel: "聆听",
            detailState: "正在聆听 · 小白助手",
            heard: "等待开口…",
            reply: "准备就绪"
        )
        schedulePush(immediate: true)
    }

    func updateHeard(_ text: String, final: Bool) {
        let clean = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        state.heard = String(clean.prefix(64))
        schedulePush(immediate: final)
    }

    func updateReply(_ text: String) {
        let clean = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        state.reply = String(clean.prefix(64))
        schedulePush(immediate: true)
    }

    func setWorking(_ working: Bool) {
        guard state.mode != .paused else { return }
        if working {
            state.mode = .working
            if state.compactLabel == "聆听" || state.compactLabel == "暂停" {
                state.compactLabel = "思考"
                state.detailState = "处理中 · 小白助手"
            }
        } else {
            state.mode = .listening
            state.compactLabel = "聆听"
            state.detailState = "正在聆听 · 小白助手"
        }
        schedulePush(immediate: true)
    }

    func setStepNote(_ note: String) {
        guard state.mode != .paused else { return }
        state.mode = .working
        state.detailState = note
        state.compactLabel = Self.shortLabel(for: note)
        schedulePush(immediate: true)
    }

    func setPaused(_ paused: Bool) {
        if paused {
            state.mode = .paused
            state.compactLabel = "暂停"
            state.detailState = "已暂停 · 共享保持连接"
        } else {
            state.mode = .listening
            state.compactLabel = "聆听"
            state.detailState = "正在聆听 · 小白助手"
        }
        schedulePush(immediate: true)
    }

    func stop() {
        pendingPush?.cancel()
        pendingPush = nil
        observation?.cancel()
        observation = nil
        let target = activity
        activity = nil
        let all = Activity<DiveActivityAttributes>.activities
        Task {
            if let target {
                await target.end(nil, dismissalPolicy: .immediate)
            }
            for item in all where item.id != target?.id {
                await item.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    func stopAsync() async {
        pendingPush?.cancel()
        pendingPush = nil
        observation?.cancel()
        observation = nil
        let target = activity
        activity = nil
        let all = Activity<DiveActivityAttributes>.activities
        if let target {
            await target.end(nil, dismissalPolicy: .immediate)
        }
        for item in all where item.id != target?.id {
            await item.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func schedulePush(immediate: Bool) {
        guard activity != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastPush
        if immediate || elapsed >= 0.35 {
            pendingPush?.cancel()
            pendingPush = nil
            pushNow()
            return
        }
        guard pendingPush == nil else { return }
        let wait = max(0.05, 0.35 - elapsed)
        pendingPush = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.pendingPush = nil
            self.pushNow()
        }
    }

    private func pushNow() {
        guard let activity else { return }
        lastPush = ProcessInfo.processInfo.systemUptime
        let snapshot = state
        Task {
            await activity.update(ActivityContent(state: snapshot, staleDate: nil))
        }
    }

    private static func shortLabel(for note: String) -> String {
        if note.contains("确认") { return "确认" }
        if note.contains("点击") || note.contains("连点") { return "点击" }
        if note.contains("滑动") { return "滑动" }
        if note.contains("拖动") { return "拖动" }
        if note.contains("粘贴") || note.contains("输入") { return "输入" }
        if note.contains("打开") { return "打开" }
        if note.contains("等待") || note.contains("加载") { return "加载" }
        if note.contains("重看") { return "重看" }
        if note.contains("思考") { return "思考" }
        return "执行"
    }

    private static func installDarwinObserversIfNeeded() {
        guard !observersInstalled else { return }
        observersInstalled = true
        DiveControlSignal.onStartOrStopRequested = {
            CallRequest.shared.ask()
        }
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center,
            nil,
            { _, _, _, _, _ in
                Task { @MainActor in LiveIsland.current?.onTogglePause?() }
            },
            DiveControlSignal.togglePause,
            nil,
            .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center,
            nil,
            { _, _, _, _, _ in
                Task { @MainActor in LiveIsland.current?.onStop?() }
            },
            DiveControlSignal.stopSession,
            nil,
            .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center,
            nil,
            { _, _, _, _, _ in
                Task { @MainActor in CallRequest.shared.ask() }
            },
            DiveControlSignal.startOrStop,
            nil,
            .deliverImmediately
        )
    }
}
