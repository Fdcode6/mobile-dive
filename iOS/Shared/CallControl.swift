import AppIntents
import Foundation
import Security
import WidgetKit

enum CallDestination: String, AppEnum {
    case toggle, start, stop, refresh
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "小白助手控制" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [.toggle: "启动或停止小白助手", .start: "启动小白助手", .stop: "停止小白助手", .refresh: "刷新状态"]
    }
}

#if !DIVE_CONTROL_EXTENSION
/// 控制中心发起通话时，是否允许自动接管/切换其他正在运行的 VPN（默认开启，与设置页同步）。
enum ControlVPN {
    static let key = "flight.controlSwitchVPN"
    static let defaultValue = true

    static func maySwitch(in store: UserDefaults = .standard) -> Bool {
        store.object(forKey: key) as? Bool ?? defaultValue
    }
}
#endif

/// 控制中心一键按钮 Intent：不切走当前 App，在后台直接唤醒主进程发起或结束语音操控。
struct DiveControlIntent: AppIntent {
    static let title: LocalizedStringResource = "小白助手"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static var supportedModes: IntentModes { .background }
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "动作") var target: CallDestination

    init() { self.target = .toggle }
    init(_ target: CallDestination) { self.target = target }

    @MainActor func perform() async throws -> some IntentResult {
        #if os(iOS) && !DIVE_CONTROL_EXTENSION
        try await ControlHost.press(target)
        #endif
        return .result()
    }
}

#if os(iOS)
// 声明录音、播报与实时活动权限，使控制中心可在后台启动共享麦克风、语音回复与灵动岛。
extension DiveControlIntent: AudioRecordingIntent, AudioPlaybackIntent, LiveActivityIntent {}
#endif

/// 主 App 与控制中心扩展共享的通话阶段状态（仅保存在独立 Keychain 分组，不接触业务密钥）。
enum CallControl: String, Codable, Sendable {
    case idle, starting, live, stopping
    static let kind = "com.fight.mobiledive.control.start"

    var action: CallDestination {
        switch self {
        case .idle: return .start
        case .starting, .live: return .stop
        case .stopping: return .refresh
        }
    }

    struct Snapshot: Codable {
        let phase: CallControl
        let time: Date

        // 若进程异常终止，超时后自动回落为 idle，避免按钮长期卡在运行态（正常通话每 60 秒无感续期一次）。
        func value(at now: Date) -> CallControl {
            let lifetime: TimeInterval
            switch phase {
            case .idle: return .idle
            case .starting: lifetime = 40
            case .live: lifetime = 90
            case .stopping: lifetime = 10
            }
            return (0..<lifetime).contains(now.timeIntervalSince(time)) ? phase : .idle
        }
    }

    private static func key(_ account: String = "phase") -> [String: Any]? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "DiveControlGroup") as? String,
              !group.isEmpty else { return nil }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: group,
            kSecAttrService as String: kind,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    static func read() -> Self {
        guard var query = key() else { return .idle }
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary, &value)
        #if DIVE_CONTROL_EXTENSION
        if result == errSecItemNotFound, let pending = key("awaiting-idle") {
            SecItemDelete(pending as CFDictionary)
        }
        #endif
        guard result == errSecSuccess,
              let data = value as? Data,
              let status = try? JSONDecoder().decode(Snapshot.self, from: data)
        else { return .idle }
        return status.value(at: Date())
    }

    #if !DIVE_CONTROL_EXTENSION
    static func hasStoredPhase() -> Bool {
        guard let query = key() else { return false }
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    static func requestIdleRead() -> Bool {
        guard var query = key("awaiting-idle") else { return false }
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValueData as String] = Data([1])
        let status = SecItemAdd(query as CFDictionary, nil)
        return status == errSecSuccess || status == errSecDuplicateItem
    }

    static func idleWasRead() -> Bool {
        guard let query = key("awaiting-idle") else { return false }
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound
    }

    func save() -> Bool {
        guard let query = Self.key() else { return false }
        if self == .idle {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        guard let data = try? JSONEncoder().encode(Snapshot(phase: self, time: Date())) else { return false }
        let fields: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }
    #endif
}

#if !DIVE_CONTROL_EXTENSION
/// 统一将主 App 通话状态同步到控制中心按钮（防止在设置页或连接自检时误把按钮变成停止键）。
@MainActor final class CallControlSync {
    private(set) var state: CallControl = .idle
    private(set) var pending: Task<Void, Never>?
    private(set) var awaitingIdle = false
    private let save: (CallControl) -> Bool
    private let reload: () -> Void
    private let requestIdleRead: () -> Bool
    private let idleWasRead: () -> Bool
    private let retry: () -> Void
    private let hasStoredPhase: () -> Bool
    private let delays: [Duration]

    nonisolated private static func defaultReload() {
        #if os(iOS)
        ControlCenter.shared.reloadControls(ofKind: CallControl.kind)
        #endif
    }

    nonisolated private static func defaultRetry() {
        #if os(iOS)
        ControlCenter.shared.reloadAllControls()
        #endif
    }

    init(
        save: @escaping (CallControl) -> Bool = { $0.save() },
        reload: @escaping () -> Void = CallControlSync.defaultReload,
        requestIdleRead: @escaping () -> Bool = CallControl.requestIdleRead,
        idleWasRead: @escaping () -> Bool = CallControl.idleWasRead,
        retry: @escaping () -> Void = CallControlSync.defaultRetry,
        hasStoredPhase: @escaping () -> Bool = CallControl.hasStoredPhase,
        delays: [Duration] = [.milliseconds(350), .milliseconds(900), .milliseconds(1800)]
    ) {
        self.save = save
        self.reload = reload
        self.requestIdleRead = requestIdleRead
        self.idleWasRead = idleWasRead
        self.retry = retry
        self.hasStoredPhase = hasStoredPhase
        self.delays = delays
    }

    func update(_ phase: SoloPhase, checking: Bool) {
        let next: CallControl
        switch checking ? .idle : phase {
        // 一进入结束流程（.stopping）立即将 Keychain 清回 .idle 并刷新控制中心，避免先刷一次 .stopping 占掉系统 WidgetKit 后台刷新节流配额。
        case .idle, .testing, .stopping: next = .idle
        case .waking, .sharing, .connecting: next = .starting
        case .live: next = .live
        }
        guard next != state else { return }
        pending?.cancel()
        pending = nil
        awaitingIdle = false
        state = next
        publish(confirmIdle: next == .idle)
    }

    /// 冷启动、覆盖安装或回到前台时：若当前并未通话，但 Keychain 仍残留上次未清理的旧状态（如 ✕ / 停止图标），立即抹除并全量刷新控制中心。
    func syncIfOutOfDate() {
        guard state == .idle else {
            publish()
            return
        }
        guard hasStoredPhase() || !idleWasRead() else { return }
        forceRefresh()
    }

    /// 控制中心按钮缓存与实际状态不一致时的单次点击强刷归位。
    func forceRefresh() {
        pending?.cancel()
        pending = nil
        _ = save(state)
        if state == .idle { awaitingIdle = requestIdleRead() }
        reload()
        retry()
        if state == .idle {
            publish(confirmIdle: true)
        }
    }

    func publish(confirmIdle: Bool = false, renewal: Bool = false) {
        let saved = save(state)
        if confirmIdle { awaitingIdle = requestIdleRead() }
        if !renewal { reload() }
        guard pending == nil, confirmIdle || !saved else { return }
        pending = Task { [weak self, delays] in
            var written = saved
            defer { if !Task.isCancelled { self?.pending = nil } }
            for delay in delays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                if written && confirmIdle && self.awaitingIdle && self.idleWasRead() { return }
                if !written { written = self.save(self.state) }
                self.retry()
                if written && !confirmIdle { return }
            }
            if confirmIdle, let first = delays.first { try? await Task.sleep(for: first) }
        }
    }
}
#endif
