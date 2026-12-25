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
    var resumeTask: ((UUID) -> Void)?
    var embedded: Bool = false
    let signOut: () -> Void
    let close: () -> Void
    @Environment(\.scenePhase) private var scene
    @State private var microphone = AVAudioApplication.shared.recordPermission
    @State private var showApps = false
    @State private var showNotebooks = false
    @State private var showBilling = false
    @State private var showLogs = false
    @State private var alerts: UNAuthorizationStatus?
    @State private var choosing = false
    @State private var doubao = RouterSetup.doubaoSaved
    @ObservedObject private var ledger = UsageLedgerStore.shared
    @ObservedObject private var logs = ExecutionLogStore.shared

    private var needsPermissionBanner: Bool {
        !paired || !signedIn || microphone == .denied || alerts == .denied
    }

    var body: some View {
        FlightPage(title: "设置", embedded: embedded, close: close) {
            // 仅在未配对、未填密钥或系统权限被关掉时才显示异常修复入口；平时就绪状态完全隐藏不占屏
            if needsPermissionBanner {
                FlightSection(title: "待处理项") {
                    if !paired {
                        Status(title: "本机配对", icon: "iphone", hue: .sky, state: "去配对", good: false,
                            id: "settings.pair") { go(.pair) }
                    }
                    if !signedIn {
                        Status(title: "火山引擎密钥", icon: "key.fill", hue: .mint, state: "去配置", good: false,
                            id: "account") { go(.signIn) }
                    }
                    if microphone == .denied {
                        Status(title: "麦克风权限已关闭", note: "开启后才能听见语音指令",
                            icon: "mic.slash.fill", hue: .rose, state: "去开启",
                            good: false, leaves: true, id: "settings.mic",
                            action: AppSettings.open)
                    }
                    if alerts == .denied {
                        Status(title: "通知权限未开启", note: "用于后台接收操作确认通知",
                            icon: "bell.slash.fill", hue: .lilac, state: "去开启",
                            good: false, leaves: true, id: "notifications",
                            action: AppSettings.notifications)
                    }
                }
            }

            // 1. 最常用的核心三项直接置顶
            FlightSection {
                Button { showBilling = true } label: {
                    FlightRow(title: "用量与账单", note: "\(ledger.settingsSubtitle())", icon: "yensign.circle.fill", hue: .mint) { RowArrow() }
                }
                .buttonStyle(RowButton()).accessibilityIdentifier("settings.billing")

                Button { choosing = true } label: {
                    FlightRow(title: "AI 模型", note: "火山方舟（\(doubao.doubaoModelTitle)）", icon: "sparkles", hue: .lilac) { RowArrow() }
                }
                .buttonStyle(RowButton()).accessibilityIdentifier("settings.brain")

                Button { showLogs = true } label: {
                    FlightRow(
                        title: "执行与排查日志",
                        note: logs.runs.isEmpty ? "开始操控后自动记录每步坐标与思考" : "已记录 \(logs.runs.count) 轮任务轨迹",
                        icon: "doc.text.magnifyingglass",
                        hue: .sky
                    ) { RowArrow() }
                }
                .buttonStyle(RowButton()).accessibilityIdentifier("settings.logs")
            }

            // 2. 语音、唤醒词与停顿节奏
            SettingsVoice()

            // 3. 应用英文词库与个人习惯记忆
            FlightSection {
                Button { showApps = true } label: {
                    FlightRow(title: "本机应用与英文词库", note: "查看语音热词，管理应用别名", icon: "square.grid.2x2", hue: .sky) { RowArrow() }
                }
                .buttonStyle(RowButton())
                .accessibilityIdentifier("settings.apps")
                Button { showNotebooks = true } label: {
                    FlightRow(title: "本地数据记录本", note: "查看、导出记录或继续任务", icon: "book.closed", hue: .mint) { RowArrow() }
                }.buttonStyle(RowButton())
            }
            SettingsMemory()

            // 4. 低频底层连接与配对维护（默认折叠收起，不碍眼、防误触，但重配/取配/改密钥功能 100% 保留）
            SettingsMaintenance(
                paired: paired,
                signedIn: signedIn,
                historyCount: historyCount,
                historyExport: historyExport,
                go: go,
                forget: { go(.forget) },
                signOut: signOut
            )

            Text("小白助手 \(Bundle.main.version)").font(.footnote).foregroundStyle(FlightPalette.detail)
                .frame(maxWidth: .infinity).textSelection(.enabled)
        }
        .sheet(isPresented: $choosing, onDismiss: { doubao = .doubaoSaved }) {
            YourAIPage(brain: brain, use: use) { choosing = false }
        }
        .sheet(isPresented: $showBilling) {
            UsageBillingPage { showBilling = false }
        }
        .sheet(isPresented: $showLogs) {
            ExecutionLogPage { showLogs = false }
        }
        .sheet(isPresented: $showApps) {
            InstalledAppsPage()
        }
        .sheet(isPresented: $showNotebooks) {
            NotebookLibrary(resume: resumeTask)
        }
        .task(id: scene) {
            guard scene == .active else { return }
            microphone = AVAudioApplication.shared.recordPermission
            alerts = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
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
    @AppStorage(VoiceTriggerChoice.modeKey) private var modeRaw = VoiceTriggerChoice.Mode.wakeStrict.rawValue
    @AppStorage(VoiceTriggerChoice.wakeWordKey) private var savedWakeWord = VoiceTriggerChoice.defaultWakeWord
    @AppStorage(VoiceTriggerChoice.chimeKey) private var chime = true
    @AppStorage(VoiceTriggerChoice.speechPauseKey) private var speechPauseRaw = VoiceTriggerChoice.SpeechPause.relaxed.rawValue
    @State private var wakeInput = ""
    @State private var editingCustomWake = false
    @FocusState private var wakeFocused: Bool

    private var mode: VoiceTriggerChoice.Mode {
        VoiceTriggerChoice.Mode(rawValue: modeRaw) ?? .wakeStrict
    }
    private var activeWakeWord: String {
        VoiceTriggerChoice.sanitize(savedWakeWord)
    }
    private var isCustomWakeActive: Bool {
        !VoiceTriggerChoice.presets.contains(activeWakeWord)
    }
    private var showCustomField: Bool {
        editingCustomWake || isCustomWakeActive
    }

    private let threeColumns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
    ]

    var body: some View {
        FlightSection(title: "语音与唤醒") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    Image(systemName: "waveform.badge.mic")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FlightPalette.action)
                        .frame(width: 34, height: 34)
                        .background(FlightPalette.actionSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("收音触发方式").font(.body.weight(.medium)).foregroundStyle(FlightPalette.ink)
                        Text(modeSubtitle).font(.footnote).foregroundStyle(FlightPalette.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                VStack(spacing: 6) {
                    ForEach(VoiceTriggerChoice.Mode.allCases) { option in
                        let selected = option == mode
                        Button {
                            modeRaw = option.rawValue
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.body)
                                    .foregroundStyle(selected ? FlightPalette.action : FlightPalette.quiet)
                                Text(option.title)
                                    .font(.subheadline.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(FlightPalette.ink)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(selected ? FlightPalette.actionSoft : FlightPalette.surface)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 12)

            if mode != .freeTalk {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 14) {
                        Image(systemName: "person.wave.2.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(FlightPalette.actionDeep)
                            .frame(width: 34, height: 34)
                            .background(FlightPalette.lilacSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("唤醒词").font(.body.weight(.medium)).foregroundStyle(FlightPalette.ink)
                            Text("执行中喊「\(activeWakeWord)停」立停；嘈杂时句尾加「\(VoiceTriggerChoice.commitTailDisplayExample(for: activeWakeWord))」秒发")
                                .font(.footnote)
                                .foregroundStyle(FlightPalette.detail)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }

                    LazyVGrid(columns: threeColumns, spacing: 8) {
                        ForEach(VoiceTriggerChoice.presets, id: \.self) { preset in
                            let picked = !editingCustomWake && activeWakeWord == preset
                            Button {
                                wakeFocused = false
                                editingCustomWake = false
                                savedWakeWord = preset
                                wakeInput = ""
                            } label: {
                                Text(preset)
                                    .font(.subheadline.weight(picked ? .semibold : .regular))
                                    .foregroundStyle(picked ? FlightPalette.action : FlightPalette.ink)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(picked ? FlightPalette.actionSoft : FlightPalette.surface)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(picked ? FlightPalette.action.opacity(0.45) : FlightPalette.border, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                        }

                        let customSelected = showCustomField
                        Button {
                            wakeInput = isCustomWakeActive ? activeWakeWord : ""
                            editingCustomWake = true
                            wakeFocused = true
                        } label: {
                            Text(isCustomWakeActive ? activeWakeWord : "自定义…")
                                .font(.subheadline.weight(customSelected ? .semibold : .regular))
                                .foregroundStyle(customSelected ? FlightPalette.action : FlightPalette.detail)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(customSelected ? FlightPalette.actionSoft : FlightPalette.surface)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(customSelected ? FlightPalette.action.opacity(0.45) : FlightPalette.border, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    if showCustomField {
                        HStack(spacing: 8) {
                            TextField("输入 2~6 字自定义唤醒词（如：阿福）", text: $wakeInput)
                                .font(.subheadline.weight(.medium))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .focused($wakeFocused)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(FlightPalette.surface))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(wakeFocused ? FlightPalette.action.opacity(0.45) : FlightPalette.border, lineWidth: 1)
                                )
                                .onSubmit {
                                    commitWakeWord()
                                    wakeFocused = false
                                }
                                .accessibilityIdentifier("settings.wakeword")

                            Button("确定") {
                                commitWakeWord()
                                wakeFocused = false
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 9)
                            .background(FlightPalette.action, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 12)
            }

            VStack(alignment: .leading, spacing: 8) {
                let currentPause = VoiceTriggerChoice.SpeechPause(rawValue: speechPauseRaw) ?? .relaxed
                HStack(spacing: 14) {
                    Image(systemName: "timer")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FlightPalette.sea)
                        .frame(width: 34, height: 34)
                        .background(FlightPalette.seaSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("说话停顿等待").font(.body.weight(.medium)).foregroundStyle(FlightPalette.ink)
                        Text(currentPause.note).font(.footnote).foregroundStyle(FlightPalette.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    ForEach(VoiceTriggerChoice.SpeechPause.allCases) { option in
                        let picked = option == currentPause
                        Button {
                            speechPauseRaw = option.rawValue
                        } label: {
                            Text(option.shortTitle)
                                .font(.subheadline.weight(picked ? .semibold : .regular))
                                .foregroundStyle(picked ? FlightPalette.action : FlightPalette.ink)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(picked ? FlightPalette.actionSoft : FlightPalette.surface)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(picked ? FlightPalette.action.opacity(0.45) : FlightPalette.border, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text("嘈杂环境小技巧：平时说完自然停顿即执行；若周围嘈杂或想秒响应，说完顺口加一句「\(VoiceTriggerChoice.commitTailDisplayExample(for: activeWakeWord))」即可立即截断背景杂音开干。")
                    .font(.caption)
                    .foregroundStyle(FlightPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 12)

            Switch(title: "指令提示音", note: "唤醒、收到指令与刹停时轻提示音与震动", icon: "bell.badge.waveform.fill", hue: .sky, on: $chime)
            SpeakSwitch()
            if speaks {
                Switch(title: "播报时保持收音", note: "开启后外放也支持叫名打断", icon: "ear.fill", hue: .rose, on: $listens)
            }
        }
    }

    private var modeSubtitle: String {
        switch mode {
        case .wakeStrict: return "喊「\(activeWakeWord)」后说指令，收到即落锁"
        case .wakeFollowUp: return "汇报完 12 秒内可顺口追问，收到即落锁"
        case .freeTalk: return "无需喊名字，随时说话直接执行"
        }
    }

    private func commitWakeWord() {
        let trimmed = wakeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            editingCustomWake = false
            return
        }
        let sanitized = VoiceTriggerChoice.sanitize(trimmed)
        savedWakeWord = sanitized
        wakeInput = sanitized
        editingCustomWake = !VoiceTriggerChoice.presets.contains(sanitized)
    }
}

private struct SettingsMemory: View {
    @State private var memory = UserMemory.text
    @FocusState private var focused: Bool

    var body: some View {
        FlightSection(title: "个人偏好记忆") {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    if memory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("例如：常用邮箱是 QQ 邮箱；点咖啡默认冰美式少冰")
                            .font(.subheadline)
                            .foregroundStyle(FlightPalette.detail.opacity(0.75))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $memory)
                        .font(.subheadline)
                        .foregroundStyle(FlightPalette.ink)
                        .focused($focused)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 68, maxHeight: 124)
                        .accessibilityIdentifier("settings.memory")
                }
                HStack(spacing: 12) {
                    Text("\(memory.count) / \(UserMemory.maxCharacters)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(FlightPalette.detail)
                    Spacer()
                    if !memory.isEmpty {
                        Button("清空") {
                            memory = ""
                            UserMemory.text = ""
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(FlightPalette.danger)
                    }
                    if focused {
                        Button("完成") { focused = false }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(FlightPalette.action)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .onChange(of: memory) { _, next in
                if next.count > UserMemory.maxCharacters {
                    memory = String(next.prefix(UserMemory.maxCharacters))
                }
                UserMemory.text = memory
            }
        }
    }
}

/// 低频连接、配对与密钥维护区（默认折叠收起，平时不占屏幕、不误触，展开后全部底层功能一个不少）。
private struct SettingsMaintenance: View {
    let paired: Bool
    let signedIn: Bool
    let historyCount: Int
    let historyExport: String?
    let go: (SettingsStep) -> Void
    let forget: () -> Void
    let signOut: () -> Void

    @AppStorage(ControlVPN.key) private var switchVPN = ControlVPN.defaultValue
    @State private var expanded = false
    @State private var leaving = false
    @State private var removing = false

    private var statusSummary: String {
        let p = paired ? "已配对" : "未配对"
        let s = signedIn ? "火山已连接" : "密钥未配置"
        return "\(p) · \(s)"
    }

    var body: some View {
        FlightSection {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(spacing: 0) {
                    Switch(
                        title: "控制中心自动接管 VPN",
                        note: "从控制中心原地启动时自动切换其他 VPN",
                        icon: "network",
                        hue: .mint,
                        on: $switchVPN
                    )

                    Divider().overlay(FlightPalette.border).padding(.leading, 56)

                    Step(title: "火山引擎密钥", note: signedIn ? "查看或更换 API Key / 语音音色" : "填写火山方舟与豆包语音密钥",
                         icon: "key.fill", hue: .mint, id: "account") { go(.signIn) }

                    if paired {
                        Divider().overlay(FlightPalette.border).padding(.leading, 56)
                        Step(title: "检查连接", note: "测试本地控制通道是否正常",
                             icon: "antenna.radiowaves.left.and.right", hue: .sky, id: "check") { go(.check) }

                        Divider().overlay(FlightPalette.border).padding(.leading, 56)
                        Step(title: "重新配对", note: "系统更新后若控制失效可重新配对",
                             icon: "link", hue: .sky, id: "settings.repair") { go(.pair) }
                    } else {
                        Divider().overlay(FlightPalette.border).padding(.leading, 56)
                        Step(title: "配对此 iPhone", note: "连接 Wi-Fi 完成本机配对",
                             icon: "iphone", hue: .sky, id: "settings.pair") { go(.pair) }
                    }

                    if historyCount > 0, let historyExport, !historyExport.isEmpty {
                        Divider().overlay(FlightPalette.border).padding(.leading, 56)
                        ShareLink(item: historyExport) {
                            FlightRow(title: "导出聊天记录", note: "分享或备份全部 \(historyCount) 条对话", icon: "square.and.arrow.up", hue: .lilac) { RowArrow() }
                        }
                        .buttonStyle(RowButton()).accessibilityIdentifier("flight.exportHistorySettings")
                    }

                    if signedIn {
                        Divider().overlay(FlightPalette.border).padding(.leading, 56)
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
                        Divider().overlay(FlightPalette.border).padding(.leading, 56)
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
            } label: {
                FlightRow(
                    title: "连接与配对维护",
                    note: "\(statusSummary) · 密钥、重配与通道检查",
                    icon: "wrench.and.screwdriver.fill",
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

private extension Bundle {
    var version: String {
        let read = { (key: String) in self.object(forInfoDictionaryKey: key) as? String ?? "" }
        return "\(read("CFBundleShortVersionString")) (\(read("CFBundleVersion")))"
    }
}
