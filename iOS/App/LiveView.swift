import AVFAudio
import SwiftUI
import UIKit

/// 「小白助手」主工作台：
/// - 原生 NavigationStack + .toolbar + .safeAreaInset，自动吃满 iOS 27 / iPhone Duo 折叠屏液态玻璃交互。
/// - 外屏（466×678）、内屏竖屏（669×951）、内屏横屏（951×669）统一采用居中单聊时间线（宽屏自动限宽 720pt 居中），交互与视觉完全一致。
struct LiveView: View {
    @ObservedObject var model: FlightLive
    @ObservedObject var setup: FlightModel
    @ObservedObject private var history: ChatHistory
    @ObservedObject private var language = LanguageStore.shared
    @AppStorage(SpeechChoice.speaks) private var speaks = SpeechChoice.aloud
    @AppStorage(SpeechChoice.listens) private var listens = true
    @AppStorage(VoiceTriggerChoice.speechPauseKey) private var speechPauseRaw = VoiceTriggerChoice.SpeechPause.relaxed.rawValue
    @Environment(\.scenePhase) private var scene
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme

    @State private var route: SubPage?
    @State private var showDoubaoSheet = false
    @State private var showModelSheet = false
    @State private var afterSettings: SettingsStep?
    @State private var confirmingClear = false
    @State private var doubao = RouterSetup.doubaoSaved
    @AppStorage("flight.completedSetup") private var completedSetup = false
    @State private var pendingCheck = false
    @State private var draft = ""
    @FocusState private var writing: Bool
    @State private var micDenied = AVAudioApplication.shared.recordPermission == .denied
    @State private var softPulse = 0
    @State private var warnPulse = 0

    init(model: FlightLive, setup: FlightModel) {
        self.model = model
        self.setup = setup
        _history = ObservedObject(wrappedValue: model.history)
    }

    private enum SubPage: Hashable {
        case settings
        case help
        case modelPicker
        case tapTest
    }

    private var idle: Bool {
        model.phase == .idle && !model.signingIn && !setup.busy && !setup.pairing
    }
    private var shouldCheck: Bool {
        setup.paired && !model.signedIn && !model.readyForLogin
    }
    private var guided: Bool {
        guard !live else { return false }
        if model.supportStep != .idle { return true }
        guard model.phase == .idle || model.checking else { return false }
        return !completedSetup || !setup.paired || !model.signedIn || model.needsPairing || setup.repairSuggested
    }
    private var live: Bool { model.phase == .live }
    private var interrupted: Bool { idle && model.fault != nil }
    private var elapsed: String {
        String(format: "%d:%02d", model.activeSeconds / 60, model.activeSeconds % 60)
    }
    private var shortModelTag: String {
        let name: String
        switch doubao.hands.id {
        case "doubao-seed-2-0-lite-260428": name = "2.0 Lite"
        case "doubao-seed-2-1-lite-260915": name = "2.1 Lite"
        case "doubao-seed-2-0-mini-260428": name = "2.0 Mini"
        case "doubao-seed-2-2-turbo-261215": name = "2.2 Turbo"
        case "doubao-seed-2-1-turbo-260628": name = "2.1 Turbo"
        default: name = doubao.hands.name
        }
        let tier = doubao.fast && doubao.hands.supportsDoubaoFast ? "高速" : "标准"
        if let badge = doubao.doubaoThinkingBadge {
            return "\(name) · \(tier) · \(badge)"
        }
        return "\(name) · \(tier)"
    }

    private func send() {
        let words = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, model.reply(words) else { return }
        softPulse += 1
        draft = ""
        writing = false
    }

    private func selectQuickModel(_ id: String) {
        guard let picked = RouterModel.doubaoTested.first(where: { $0.id == id }) else { return }
        doubao.hands = picked
        RouterSetup.doubaoSaved = doubao
        softPulse += 1
    }

    private func setQuickFast(_ fast: Bool) {
        doubao.fast = fast
        RouterSetup.doubaoSaved = doubao
        softPulse += 1
    }

    private func setQuickThinking(_ thinking: RouterTuning.Thinking?) {
        var t = doubao.tuning
        t.thinking = thinking
        doubao.tuning = t
        RouterSetup.doubaoSaved = doubao
        softPulse += 1
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let isCompactHeight = geo.size.height < 720

                Group {
                    if guided {
                        FlightGuide(
                            model: model, device: setup,
                            finish: {
                                pendingCheck = false
                                model.dismissError()
                                completedSetup = true
                            }, test: { route = .tapTest }, configure: { showDoubaoSheet = true })
                    } else {
                        singlePaneBody(compactHeight: isCompactHeight)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .foregroundStyle(FlightPalette.ink)
            .background { FlightSky(calm: true) }
            .navigationTitle(guided ? "小白助手" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { nativeToolbar }
            .animation(reduced ? nil : .smooth(duration: 0.24), value: model.phase)
            .navigationDestination(item: $route) { page in
                switch page {
                case .settings:
                    SettingsPage(
                        paired: setup.paired, signedIn: model.signedIn, canSignIn: setup.paired,
                        brain: model.brain, use: model.use,
                        go: { step in
                            afterSettings = step
                            route = nil
                        },
                        clearHistory: {
                            history.clearAll()
                            warnPulse += 1
                        },
                        historyCount: history.entries.count,
                        historyExport: history.entries.isEmpty ? nil : history.exportText(),
                        embedded: true,
                        signOut: model.signOut,
                        close: { route = nil })
                case .help:
                    HelpPage(embedded: true) { route = nil }
                case .modelPicker:
                    YourAIPage(brain: model.brain, use: model.use, embedded: true) { route = nil }
                case .tapTest:
                    FlightView(model: setup)
                        .navigationTitle("单次点击测试")
                        .navigationBarTitleDisplayMode(.inline)
                        .navigationBarBackButtonHidden(setup.busy || setup.pairing)
                }
            }
        }
        .tint(FlightPalette.ink)
        .sensoryFeedback(.impact(weight: .light), trigger: softPulse)
        .sensoryFeedback(.warning, trigger: warnPulse)
        .sensoryFeedback(.impact(weight: .medium), trigger: model.networkPrompt == .turnOnAirplane)
        .sensoryFeedback(.success, trigger: model.networkPrompt == .turnOffAirplane)
        .sheet(isPresented: $showDoubaoSheet) {
            DoubaoPage(save: { config in
                let trouble = await model.connect(doubao: config)
                if trouble == nil { showDoubaoSheet = false }
                return trouble
            }, close: { showDoubaoSheet = false })
        }
        .sheet(isPresented: $showModelSheet) {
            quickModelSheet
                .presentationDetents([.height(510), .large])
                .presentationDragIndicator(.visible)
        }
        .alert("管理历史对话（共 \(history.entries.count) 条）", isPresented: $confirmingClear) {
            if history.entries.count > 20 {
                Button("仅保留最近 20 条") {
                    history.keepRecent(20)
                    warnPulse += 1
                }
            }
            Button("清空全部记录", role: .destructive) {
                history.clearAll()
                warnPulse += 1
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅清理本机历史对话，不影响配对、灵动岛和火山引擎密钥。")
        }
        .onChange(of: route) { old, next in
            if old != nil && next == nil {
                doubao = .doubaoSaved
                finishSettingsAction()
            }
        }
        .onChange(of: setup.paired) { _, paired in
            model.pairingChanged()
            pendingCheck = paired
            completedSetup = false
        }
        .onAppear {
            doubao = .doubaoSaved
            if setup.paired && !completedSetup { pendingCheck = true }
        }
        .onChange(of: setup.pairingRevision) { _, _ in
            model.pairingChanged()
            completedSetup = false
            pendingCheck = true
        }
        .onChange(of: model.needsPairing) { _, needed in
            if needed { completedSetup = false }
        }
        .task(id: pendingCheck && scene == .active && idle && route == nil && !showDoubaoSheet) {
            guard pendingCheck, setup.paired, scene == .active, idle, route == nil, !showDoubaoSheet else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard pendingCheck, setup.paired, scene == .active, idle, route == nil, !showDoubaoSheet,
                UIApplication.shared.isProtectedDataAvailable
            else { return }
            pendingCheck = false
            model.checkConnection()
        }
        .onChange(of: CallRequest.shared.asked != nil && scene == .active, initial: true) { _, waiting in
            if waiting, let action = CallRequest.shared.take() { Task { await pressed(action) } }
        }
        .onChange(of: model.supportStep) { _, step in
            if step == .offer { completedSetup = false }
        }
        .onChange(of: scene) { _, phase in
            if phase == .active {
                micDenied = AVAudioApplication.shared.recordPermission == .denied
                doubao = .doubaoSaved
            }
        }
    }

    // MARK: - 原生 Apple 导航工具栏（对齐豆包单色黑/白图标，全部单点直达）

    @ToolbarContentBuilder
    private var nativeToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                softPulse += 1
                route = .settings
            } label: {
                Image(systemName: "gearshape")
                    .foregroundStyle(FlightPalette.ink)
            }
            .disabled(!idle)
            .accessibilityLabel("设置")
            .accessibilityIdentifier("flight.settings")
        }

        if !guided && !history.entries.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    softPulse += 1
                    confirmingClear = true
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(FlightPalette.ink)
                }
                .accessibilityLabel("清空历史记录")
                .accessibilityIdentifier("flight.clearHistory")
            }
        }

        ToolbarItem(placement: .topBarTrailing) {
            if guided && setup.paired && model.signedIn && model.supportStep != .offer && !model.needsPairing && !setup.repairSuggested {
                Button {
                    pendingCheck = false
                    model.dismissError()
                    completedSetup = true
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(FlightPalette.ink)
                }
                .disabled(!idle)
                .accessibilityLabel("关闭引导")
                .accessibilityIdentifier("flight.skip")
            } else {
                Button {
                    softPulse += 1
                    route = .help
                } label: {
                    Image(systemName: "questionmark.circle")
                        .foregroundStyle(FlightPalette.ink)
                }
                .disabled(!idle)
                .accessibilityLabel("使用说明")
                .accessibilityIdentifier("flight.help")
            }
        }
    }

    // MARK: - 顶部常驻居中标题与模型切换（点击弹出居中原生半屏 Sheet，彻底告别歪斜气泡菜单）

    private func topModelHeader(compactHeight: Bool) -> some View {
        HStack {
            Spacer(minLength: 0)
            Button {
                softPulse += 1
                showModelSheet = true
            } label: {
                VStack(spacing: 2) {
                    HStack(spacing: 4) {
                        Text("小白助手")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(FlightPalette.ink)
                        if idle {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(FlightPalette.quiet)
                        }
                    }
                    HStack(spacing: 3) {
                        if doubao.fast && doubao.hands.supportsDoubaoFast {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(FlightPalette.action)
                        }
                        Text(shortModelTag)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(FlightPalette.quiet)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!idle)
            .accessibilityLabel("切换豆包模型与推理通道")
            .accessibilityIdentifier("flight.modelPill")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, compactHeight ? 4 : 8)
        .padding(.bottom, 10)
        .background(
            FlightPalette.bg
                .ignoresSafeArea(edges: .top)
        )
    }

    private var quickModelSheet: some View {
        let quickModels: [(id: String, title: String, sub: String)] = [
            ("doubao-seed-2-0-lite-260428", "Doubao-Seed 2.0 Lite（推荐）", "GUI 专精 · 识别与点击均衡（支持高速）"),
            ("doubao-seed-2-1-turbo-260628", "Doubao-Seed 2.1 Turbo (GUI)", "旗舰 GUI Agent · 复杂界面推理更强"),
            ("doubao-seed-2-1-lite-260915", "Doubao-Seed 2.1 Lite", "新一代轻量多模态 · 反应快（支持高速）"),
            ("doubao-seed-2-0-mini-260428", "Doubao-Seed 2.0 Mini", "极速轻量 · 更低消耗（支持高速）"),
        ]
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("推理通道")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(FlightPalette.detail)
                            .padding(.horizontal, 4)

                        HStack(spacing: 10) {
                            tierOptionButton(
                                title: "高速 Fast",
                                note: "约 1 秒响应",
                                icon: "bolt.fill",
                                selected: doubao.fast
                            ) { setQuickFast(true) }

                            tierOptionButton(
                                title: "常规标准",
                                note: "更省费用",
                                icon: "leaf.fill",
                                selected: !doubao.fast
                            ) { setQuickFast(false) }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("思考深度")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(FlightPalette.detail)
                            .padding(.horizontal, 4)

                        let thinkingItems: [(label: String, value: RouterTuning.Thinking?)] = [
                            ("自动", nil),
                            ("轻度", .low),
                            ("中度", .medium),
                            ("深度", .high),
                        ]
                        HStack(spacing: 8) {
                            ForEach(thinkingItems, id: \.label) { item in
                                let picked: Bool = {
                                    if item.value == nil {
                                        return doubao.tuning.thinking == nil || doubao.tuning.thinking == .off || doubao.tuning.thinking == .minimal
                                    }
                                    return doubao.tuning.thinking == item.value
                                }()
                                Button {
                                    setQuickThinking(item.value)
                                } label: {
                                    Text(item.label)
                                        .font(.subheadline.weight(picked ? .semibold : .regular))
                                        .foregroundStyle(picked ? FlightPalette.action : FlightPalette.ink)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(picked ? FlightPalette.actionSoft : FlightPalette.card)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(picked ? FlightPalette.action.opacity(0.45) : FlightPalette.border, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Text(doubao.tuning.thinking == nil
                             ? "自动：平时极速响应，卡壳时自动升档到轻度破局"
                             : "已固定为\(doubao.doubaoThinkingTitle)思考，下次开始操控生效")
                            .font(.caption2)
                            .foregroundStyle(FlightPalette.detail)
                            .padding(.horizontal, 4)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("说话停顿等待")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(FlightPalette.detail)
                            .padding(.horizontal, 4)

                        let currentPause = VoiceTriggerChoice.SpeechPause(rawValue: speechPauseRaw) ?? .relaxed
                        HStack(spacing: 8) {
                            ForEach(VoiceTriggerChoice.SpeechPause.allCases) { option in
                                let picked = option == currentPause
                                Button {
                                    softPulse += 1
                                    speechPauseRaw = option.rawValue
                                } label: {
                                    Text(option.shortTitle)
                                        .font(.subheadline.weight(picked ? .semibold : .regular))
                                        .foregroundStyle(picked ? FlightPalette.action : FlightPalette.ink)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(picked ? FlightPalette.actionSoft : FlightPalette.card)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(picked ? FlightPalette.action.opacity(0.45) : FlightPalette.border, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Text(currentPause.note)
                            .font(.caption2)
                            .foregroundStyle(FlightPalette.detail)
                            .padding(.horizontal, 4)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("常用豆包模型")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(FlightPalette.detail)
                            .padding(.horizontal, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(quickModels.enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 {
                                    Rectangle()
                                        .fill(FlightPalette.border.opacity(0.7))
                                        .frame(height: 0.75)
                                        .padding(.leading, 16)
                                }
                                let active = doubao.hands.id == item.id
                                Button {
                                    selectQuickModel(item.id)
                                    showModelSheet = false
                                } label: {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(FlightPalette.ink)
                                            Text(item.sub)
                                                .font(.caption)
                                                .foregroundStyle(FlightPalette.detail)
                                        }
                                        Spacer(minLength: 8)
                                        Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(active ? FlightPalette.action : FlightPalette.border)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .background(FlightPalette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(FlightPalette.border.opacity(0.65), lineWidth: 0.75)
                        )
                    }

                    Button {
                        showModelSheet = false
                        route = .modelPicker
                    } label: {
                        HStack {
                            Label("查看全部模型与参数说明", systemImage: "slider.horizontal.3")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(FlightPalette.ink)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(FlightPalette.quiet)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 13)
                        .background(FlightPalette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(FlightPalette.border.opacity(0.65), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
            .background(FlightPalette.sheet.ignoresSafeArea())
            .navigationTitle("切换模型与通道")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showModelSheet = false
                    } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(FlightPalette.ink)
                    }
                    .accessibilityLabel("关闭")
                }
            }
        }
    }

    private func tierOptionButton(title: String, note: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selected ? FlightPalette.action : FlightPalette.detail)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? FlightPalette.action : FlightPalette.ink)
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(selected ? FlightPalette.action.opacity(0.8) : FlightPalette.detail)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(
                selected ? FlightPalette.actionSoft : FlightPalette.card,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(selected ? FlightPalette.action : FlightPalette.border.opacity(0.75), lineWidth: selected ? 1.5 : 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 统一居中单栏布局（外屏 466×678 / 内屏竖屏 669×951 / 内屏横屏 951×669 / 直板机）

    private func singlePaneBody(compactHeight: Bool) -> some View {
        chatStream(compactHeight: compactHeight, maxWidth: 720)
            .safeAreaInset(edge: .top, spacing: 0) {
                topModelHeader(compactHeight: compactHeight)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomDock(compactHeight: compactHeight)
            }
    }

    // MARK: - 统一单聊时间线

    private func chatStream(compactHeight: Bool, maxWidth: CGFloat) -> some View {
        GeometryReader { scrollGeo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: compactHeight ? 10 : 14) {
                        if history.entries.isEmpty && !(interrupted && model.fault != nil) {
                            emptyWelcome(compactHeight: compactHeight)
                                .frame(minHeight: max(220, scrollGeo.size.height - (compactHeight ? 24 : 44)))
                        } else {
                            if history.entries.isEmpty {
                                emptyWelcome(compactHeight: compactHeight)
                                    .padding(.top, compactHeight ? 12 : 24)
                            } else {
                                LazyVStack(spacing: 12) {
                                    ForEach(Array(history.entries.enumerated()), id: \.element.id) { index, entry in
                                        if shouldShowTimestamp(at: index) {
                                            Text(formatTimestamp(entry.createdAt))
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(FlightPalette.quiet)
                                                .padding(.top, index == 0 ? 4 : 10)
                                        }
                                        ChatBubbleRow(
                                            entry: entry,
                                            liveStep: entry.isDraft && entry.role == .assistant ? model.liveStep : "",
                                            onCopy: {
                                                UIPasteboard.general.string = entry.text
                                                softPulse += 1
                                            },
                                            onDelete: {
                                                history.deleteEntry(entry.id)
                                                warnPulse += 1
                                            }
                                        )
                                    }
                                }
                            }
                        }

                        if let ask = model.ask, live {
                            consentCard(ask).id("consent-card")
                        }

                        if interrupted, let fault = model.fault {
                            faultCard(fault).id("fault-card")
                        }

                        Color.clear.frame(height: 16).id("chat-bottom")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, compactHeight ? 8 : 12)
                    .padding(.bottom, 10)
                    .frame(maxWidth: maxWidth)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: history.entries) { _, _ in
                    withAnimation(reduced ? nil : .easeOut(duration: 0.22)) {
                        proxy.scrollTo("chat-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: model.ask?.id) { _, _ in
                    withAnimation(reduced ? nil : .easeOut(duration: 0.22)) {
                        proxy.scrollTo("chat-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: model.fault?.code) { _, _ in
                    withAnimation(reduced ? nil : .easeOut(duration: 0.22)) {
                        proxy.scrollTo("chat-bottom", anchor: .bottom)
                    }
                }
                .onAppear {
                    proxy.scrollTo("chat-bottom", anchor: .bottom)
                }
            }
        }
    }

    private func emptyWelcome(compactHeight: Bool) -> some View {
        let chips: [(icon: String, text: String, tint: Color)] = [
            ("bag.fill", "问电商客服", FlightPalette.action),
            ("message.fill", "帮我发微信", FlightPalette.sea),
            ("map.fill", "搜附近美食", FlightPalette.warn),
            ("plus.forwardslash.minus", "打开计算器", FlightPalette.actionDeep),
        ]
        return VStack(spacing: compactHeight ? 16 : 22) {
            XiaobaiMark(size: compactHeight ? 54 : 62, showBadge: true)

            VStack(spacing: 6) {
                Text("有什么可以帮你？")
                    .font((compactHeight ? Font.title3 : Font.title2).weight(.bold))
                    .tracking(-0.3)
                    .foregroundStyle(FlightPalette.ink)
                Text(micDenied ? "请先在系统设置中开启麦克风权限" : "说出需求，小白帮你操作手机")
                    .font(.subheadline)
                    .foregroundStyle(micDenied ? FlightPalette.danger : FlightPalette.detail)
            }

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                spacing: 10
            ) {
                ForEach(chips, id: \.text) { chip in
                    HStack(spacing: 7) {
                        Image(systemName: chip.icon)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(chip.tint)
                        Text(chip.text)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(FlightPalette.ink)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 12)
                    .padding(.vertical, compactHeight ? 10 : 12)
                    .background(FlightPalette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(FlightPalette.border.opacity(0.65), lineWidth: 0.75))
                }
            }
            .frame(maxWidth: 320)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private func consentCard(_ ask: OwnerAsk) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(FlightPalette.warn)
                Text("需要你确认")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(FlightPalette.warn)
            }
            Text(verbatim: ask.text)
                .font(.body.weight(.medium))
                .foregroundStyle(FlightPalette.ink)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("flight.ask")
            HStack(spacing: 10) {
                Button("不允许") {
                    warnPulse += 1
                    model.allow(false)
                }
                .buttonStyle(FlightButton(.quiet))
                .accessibilityIdentifier("flight.deny")
                Button("允许") {
                    softPulse += 1
                    model.allow(true)
                }
                .buttonStyle(FlightButton(.primary))
                .accessibilityIdentifier("flight.allow")
            }
        }
        .padding(16)
        .background(FlightPalette.warnSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(FlightPalette.warn.opacity(0.28), lineWidth: 1)
        )
    }

    private func faultCard(_ fault: FlightFault) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(FlightPalette.danger)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(fault.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(FlightPalette.ink)
                    Text(fault.message)
                        .font(.footnote)
                        .foregroundStyle(FlightPalette.detail)
                        .lineSpacing(2)
                }
                Spacer(minLength: 0)
            }
            if !fault.steps.isEmpty {
                FaultSteps(fault: fault)
            }
            HStack(spacing: 20) {
                FaultDetailsButton(fault: fault, report: model.report)
                Button("关闭", action: model.dismissError)
                    .buttonStyle(FlightTextButton())
                    .accessibilityIdentifier("flight.dismiss")
                Spacer()
            }
        }
        .padding(16)
        .background(FlightPalette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(FlightPalette.danger.opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: - 底部悬浮控制底座（1:1 豆包纯净白底 + 无透字遮挡）

    private func bottomDock(compactHeight: Bool) -> some View {
        Group {
            if live {
                liveDock(compactHeight: compactHeight)
                    .padding(12)
                    .background(
                        FlightPalette.card,
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(FlightPalette.border, lineWidth: 1)
                    )
            } else if !idle {
                busyDock
                    .padding(.horizontal, 16)
                    .padding(.vertical, model.networkPrompt == .none ? 12 : 14)
                    .background(
                        busyCardBackground,
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(busyCardBorder, lineWidth: model.networkPrompt == .none ? 1 : 1.5)
                    )
                    .transaction { $0.animation = nil }
            } else {
                idleDock
            }
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, compactHeight ? 10 : 14)
        .frame(maxWidth: .infinity)
        .background(
            FlightPalette.bg
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private var idleDock: some View {
        HStack(spacing: 10) {
            primaryIdleActionButton

            Button {
                softPulse += 1
                speaks.toggle()
            } label: {
                Image(systemName: speaks ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(speaks ? FlightPalette.ink : FlightPalette.quiet)
                    .frame(width: 52, height: 52)
                    .background(FlightPalette.card, in: Circle())
                    .overlay(Circle().stroke(FlightPalette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(speaks ? "关闭语音播报" : "开启语音播报")
            .accessibilityIdentifier("flight.speak")
        }
    }

    @ViewBuilder
    private var primaryIdleActionButton: some View {
        if interrupted, let fault = model.fault, fault.fix == .appSettings {
            dockButton("打开系统设置", icon: "gearshape", id: "settings.open", action: AppSettings.open)
        } else if interrupted, let fault = model.fault, fault.fix == .pair {
            dockButton("重新配对", icon: "link", id: "repair", action: setup.pair)
        } else if !setup.paired {
            dockButton("配对本机", icon: "iphone", id: "pair", action: setup.pair)
        } else if shouldCheck {
            dockButton("检查连接", icon: "checkmark.circle", id: "verify", action: model.checkConnection)
        } else if !model.signedIn {
            dockButton("配置火山引擎", icon: "key.fill", id: "connect") { showDoubaoSheet = true }
        } else if micDenied {
            dockButton("打开系统设置", icon: "gearshape", id: "microphone", action: AppSettings.open)
        } else {
            Button {
                softPulse += 1
                model.start()
            } label: {
                Label(interrupted ? "重新开始语音操控" : "开始语音操控", systemImage: interrupted ? "arrow.clockwise" : "mic.fill")
            }
            .buttonStyle(FlightButton(.primary, large: true))
            .accessibilityIdentifier("flight.start")
        }
    }

    private var busyCardBackground: Color {
        switch model.networkPrompt {
        case .none: FlightPalette.card
        case .turnOnAirplane, .turnOffAirplaneFirst: FlightPalette.actionSoft
        case .turnOffAirplane: FlightPalette.seaSoft
        }
    }

    private var busyCardBorder: Color {
        switch model.networkPrompt {
        case .none: FlightPalette.border
        case .turnOnAirplane, .turnOffAirplaneFirst: FlightPalette.action.opacity(0.45)
        case .turnOffAirplane: FlightPalette.sea.opacity(0.5)
        }
    }

    @ViewBuilder
    private var busyDock: some View {
        if model.networkPrompt != .none {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: model.networkPrompt == .turnOffAirplane ? "checkmark.circle.fill" : "airplane")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(model.networkPrompt == .turnOffAirplane ? FlightPalette.sea : FlightPalette.action)
                    Text(busyTitle)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(model.networkPrompt == .turnOffAirplane ? FlightPalette.sea : FlightPalette.action)
                    Spacer(minLength: 6)
                    Button("取消") {
                        warnPulse += 1
                        model.stop()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(FlightPalette.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(FlightPalette.card.opacity(0.9), in: Capsule())
                    .overlay(Capsule().stroke(FlightPalette.border, lineWidth: 1))
                    .accessibilityIdentifier("flight.stop")
                }
                Text(busyDetail)
                    .font(.subheadline)
                    .foregroundStyle(FlightPalette.ink)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(spacing: 12) {
                ProgressView()
                    .tint(FlightPalette.action)
                VStack(alignment: .leading, spacing: 2) {
                    Text(busyTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FlightPalette.ink)
                    Text(busyDetail)
                        .font(.caption)
                        .foregroundStyle(FlightPalette.detail)
                        .lineLimit(3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("取消") {
                    warnPulse += 1
                    if setup.pairing || setup.busy { setup.stop() } else { model.stop() }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(FlightPalette.ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(FlightPalette.surfaceSoft, in: Capsule())
                .overlay(Capsule().stroke(FlightPalette.border, lineWidth: 1))
                .disabled(model.phase == .stopping || model.supportStep == .installing)
                .accessibilityIdentifier("flight.stop")
            }
            .padding(.vertical, 2)
        }
    }

    private func liveDock(compactHeight: Bool) -> some View {
        VStack(spacing: compactHeight ? 7 : 9) {
            HStack(spacing: 8) {
                statusPill
                Spacer(minLength: 6)
                Text(elapsed)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(FlightPalette.detail)
            }

            if model.ask == nil {
                textComposer
            }

            HStack(spacing: 10) {
                Button {
                    softPulse += 1
                    model.togglePause()
                } label: {
                    Label(model.userPaused ? "继续聆听" : "暂停", systemImage: model.userPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(FlightButton(model.userPaused ? .primary : .quiet))
                .accessibilityIdentifier("flight.pause")

                Button {
                    warnPulse += 1
                    model.stop()
                } label: {
                    Label("结束共享", systemImage: "stop.fill")
                }
                .buttonStyle(FlightButton(.danger))
                .accessibilityIdentifier("flight.stop")
            }
        }
    }

    private var statusPill: some View {
        let dotColor: Color = model.userPaused ? FlightPalette.warn : model.working ? FlightPalette.action : FlightPalette.seaBright
        let statusText: String = model.userPaused ? "已暂停 · 共享保持连接" : !model.liveStep.isEmpty ? model.liveStep : "正在聆听"
        return HStack(spacing: 6) {
            Circle().fill(dotColor).frame(width: 7, height: 7)
            Text(statusText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(dotColor)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            model.userPaused ? FlightPalette.warnSoft : model.working ? FlightPalette.actionSoft : FlightPalette.seaSoft,
            in: Capsule()
        )
    }

    private var textComposer: some View {
        HStack(spacing: 8) {
            TextField("给小白助手发文字指令…", text: $draft, axis: .vertical)
                .lineLimit(1...3)
                .focused($writing)
                .submitLabel(.send)
                .onChange(of: draft) { _, text in
                    if text.hasSuffix("\n") { send() }
                }
                .padding(.leading, 14)
                .padding(.vertical, 9)
                .accessibilityIdentifier("flight.reply")
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(FlightPalette.action, in: Circle())
            }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.35 : 1)
            .padding(.trailing, 5)
            .accessibilityLabel("发送")
            .accessibilityIdentifier("flight.send")
        }
        .background(FlightPalette.surfaceSoft, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(FlightPalette.border, lineWidth: 1))
    }

    private func dockButton(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button {
            softPulse += 1
            action()
        } label: {
            Label(title, systemImage: icon)
        }
        .buttonStyle(FlightButton(.primary, large: true))
        .accessibilityIdentifier("flight." + id)
    }

    private var busyTitle: String {
        if setup.pairing || setup.busy { return L(setup.title) }
        switch model.networkPrompt {
        case .turnOffAirplaneFirst: return "请先关闭飞行模式"
        case .turnOnAirplane: return "第 1 步：请打开飞行模式"
        case .turnOffAirplane: return "第 2 步：已连上，请关闭飞行模式"
        case .none: break
        }
        switch model.phase {
        case .sharing: return "共享你的屏幕"
        case .waking, .connecting: return model.checking ? "正在检查控制通道" : "正在准备连接"
        case .stopping: return "正在结束通话"
        default: return "处理中"
        }
    }

    private var busyDetail: String {
        if setup.pairing || setup.busy { return L(setup.info) }
        if !model.status.isEmpty { return L(model.status) }
        switch model.phase {
        case .sharing: return "打开麦克风，选择“共享整个屏幕”，点空白处关闭面板。"
        case .stopping: return "正在关闭麦克风、灵动岛和屏幕共享。"
        default: return "请保持小白助手处于前台。"
        }
    }

    private func shouldShowTimestamp(at index: Int) -> Bool {
        guard index > 0 else { return true }
        let prev = history.entries[index - 1].createdAt
        let curr = history.entries[index].createdAt
        return curr.timeIntervalSince(prev) >= 20 * 60 || !Calendar.current.isDate(prev, inSameDayAs: curr)
    }

    private func formatTimestamp(_ date: Date) -> String {
        let cal = Calendar.current
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        if cal.isDateInToday(date) {
            f.dateFormat = "今天 HH:mm"
        } else if cal.isDateInYesterday(date) {
            f.dateFormat = "昨天 HH:mm"
        } else {
            f.dateFormat = "M月d日 HH:mm"
        }
        return f.string(from: date)
    }

    private func pressed(_ action: CallRequest.Action = .toggle) async {
        if live {
            if action == .toggle { model.stop() }
            return
        }
        guard model.phase == .idle else { return }
        afterSettings = nil
        route = nil
        showDoubaoSheet = false
        showModelSheet = false
        for _ in 0..<50 where !(model.phase == .idle && UIApplication.shared.applicationState == .active) {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        guard !guided, idle else { return }
        model.start()
    }

    private func finishSettingsAction() {
        let action = afterSettings
        afterSettings = nil
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable, idle else { return }
        switch action {
        case .signIn: showDoubaoSheet = true
        case .pair: setup.pair()
        case .guide:
            model.pairingChanged()
            completedSetup = false
        case .check: model.checkConnection()
        case .test: route = .tapTest
        case .forget: setup.forget()
        case nil: break
        }
    }
}

// MARK: - 气泡行组件（支持长按原生菜单复制 / 单条删除）

private struct ChatBubbleRow: View {
    let entry: ChatHistory.Entry
    let liveStep: String
    let onCopy: () -> Void
    let onDelete: () -> Void
    @State private var expanded = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        switch entry.role {
        case .system:
            Text(entry.text)
                .font(.caption2)
                .foregroundStyle(FlightPalette.quiet)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity)
        case .user:
            HStack {
                Spacer(minLength: 52)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(verbatim: entry.text)
                        .font(.body)
                        .foregroundStyle(.white)
                        .lineSpacing(3)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 10)
                        .background(
                            FlightPalette.action.opacity(entry.isDraft ? 0.78 : 1),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )
                        .contextMenu {
                            Button(action: onCopy) { Label("复制文字", systemImage: "doc.on.doc") }
                            Button(role: .destructive, action: onDelete) { Label("删除这条记录", systemImage: "trash") }
                        }
                    if entry.isDraft {
                        Text("识别中…")
                            .font(.caption2)
                            .foregroundStyle(FlightPalette.quiet)
                    }
                }
            }
        case .assistant:
            HStack {
                VStack(alignment: .leading, spacing: 9) {
                    if !entry.steps.isEmpty {
                        stepDrawer
                    }
                    if entry.isDraft && !liveStep.isEmpty {
                        HStack(spacing: 6) {
                            ProgressView()
                                .scaleEffect(0.72)
                                .tint(FlightPalette.action)
                            Text(liveStep)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(FlightPalette.action)
                        }
                    }
                    if !entry.text.isEmpty {
                        Text(verbatim: entry.text)
                            .font(.body)
                            .foregroundStyle(FlightPalette.ink)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 12)
                .background(
                    FlightPalette.surface,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .contextMenu {
                    if !entry.text.isEmpty {
                        Button(action: onCopy) { Label("复制回复", systemImage: "doc.on.doc") }
                    }
                    Button(role: .destructive, action: onDelete) { Label("删除这条记录", systemImage: "trash") }
                }

                Spacer(minLength: 24)
            }
        }
    }

    private var stepDrawer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(FlightPalette.sea)
                    Text("已执行 \(entry.steps.count) 步")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(FlightPalette.ink)
                    if !expanded, let last = entry.steps.last {
                        Text("· \(last)")
                            .font(.caption)
                            .foregroundStyle(FlightPalette.detail)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(FlightPalette.quiet)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(FlightPalette.card.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(entry.steps.enumerated()), id: \.offset) { idx, step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(idx + 1).")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(FlightPalette.quiet)
                            Text(step)
                                .font(.caption)
                                .foregroundStyle(FlightPalette.detail)
                        }
                    }
                }
                .padding(.leading, 8)
                .padding(.bottom, 2)
            }
        }
    }
}
