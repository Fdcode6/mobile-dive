import AVFAudio
import SwiftUI
import UIKit

/// 主页面：仅由用户手动触发连接与共享屏幕，界面精简纯中文，直连豆包全链路。
struct LiveView: View {
    @ObservedObject var model: FlightLive
    @ObservedObject var setup: FlightModel
    @ObservedObject private var language = LanguageStore.shared
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var sheet: Panel?
    @State private var afterSheet: SettingsStep?
    @State private var showTest = false
    @AppStorage("flight.completedSetup") private var completedSetup = false
    @State private var pendingCheck = false
    @State private var draft = ""
    @State private var turns = 0.0
    @FocusState private var writing: Bool
    @State private var micDenied = AVAudioApplication.shared.recordPermission == .denied

    private enum Panel: String, Identifiable {
        case settings = "设置"
        case help = "使用说明"
        case doubao = "火山引擎"
        var id: String { rawValue }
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
    private var level: Double {
        model.level.isFinite ? max(0, min(1, Double(model.level))) : 0
    }
    private var paused: Bool { sheet != nil || showTest || scene != .active }
    private var answer: String? {
        guard idle, setup.paired, model.signedIn, !interrupted, !micDenied,
            let text = model.lastAnswer, !text.isEmpty
        else { return nil }
        return text
    }
    private var said: String? {
        guard live, model.ask == nil, let text = model.lastAnswer, !text.isEmpty else { return nil }
        return text
    }
    private func send() {
        let words = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, model.reply(words) else { return }
        draft = ""
        writing = false
    }
    private var settled: Bool {
        idle && !interrupted && setup.paired && model.signedIn && !micDenied
    }
    private var elapsed: String {
        String(format: "%d:%02d", model.activeSeconds / 60, model.activeSeconds % 60)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header.padding(.horizontal, 18).padding(.top, 6)
                if guided {
                    FlightGuide(
                        model: model, device: setup,
                        finish: {
                            pendingCheck = false
                            model.dismissError()
                            completedSetup = true
                        }, test: { showTest = true }, configure: { sheet = .doubao })
                } else {
                    ScrollView {
                        VStack(spacing: 32) {
                            orb
                            message
                            if typeSize.isAccessibilitySize { disclosure }
                        }
                        .frame(maxWidth: 390).frame(maxWidth: .infinity)
                        .padding(.horizontal, 22).padding(.vertical, 18)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .defaultScrollAnchor(.center, for: .alignment)
                    VStack(spacing: 14) {
                        action
                        if !typeSize.isAccessibilitySize { disclosure }
                    }
                    .frame(maxWidth: 370)
                    .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 16)
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(FlightPalette.ink)
            .background { FlightSky() }
            .animation(reduced ? nil : .smooth(duration: 0.32), value: model.phase)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showTest) {
                FlightView(model: setup)
                    .navigationTitle("单次点击测试")
                    .navigationBarTitleDisplayMode(.inline)
                    .navigationBarBackButtonHidden(setup.busy || setup.pairing)
                    .toolbar(.visible, for: .navigationBar)
            }
        }
        .preferredColorScheme(.light)
        .tint(FlightPalette.action)
        .sheet(item: $sheet, onDismiss: finishSheet) { panel in
            Group {
                switch panel {
                case .settings:
                    SettingsPage(
                        paired: setup.paired, signedIn: model.signedIn, canSignIn: setup.paired,
                        brain: model.brain, use: model.use,
                        go: { step in
                            afterSheet = step
                            sheet = nil
                        }, signOut: model.signOut, close: { sheet = nil })
                case .help: HelpPage { sheet = nil }
                case .doubao:
                    DoubaoPage(save: { config in
                        let trouble = await model.connect(doubao: config)
                        if trouble == nil { sheet = nil }
                        return trouble
                    }, close: { sheet = nil })
                }
            }
            .preferredColorScheme(.light)
        }
        .onChange(of: setup.paired) { _, paired in
            model.pairingChanged()
            pendingCheck = paired
            completedSetup = false
        }
        .onAppear {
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
        .task(id: pendingCheck && scene == .active && idle && sheet == nil && !showTest) {
            guard pendingCheck, setup.paired, scene == .active, idle, sheet == nil, !showTest else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard pendingCheck, setup.paired, scene == .active, idle, sheet == nil, !showTest,
                UIApplication.shared.isProtectedDataAvailable
            else { return }
            pendingCheck = false
            model.checkConnection()
        }
        .onChange(of: CallRequest.shared.asked != nil && scene == .active, initial: true) { _, waiting in
            if waiting, CallRequest.shared.take() { Task { await pressed() } }
        }
        .onChange(of: model.supportStep) { _, step in
            if step == .offer { completedSetup = false }
        }
        .onChange(of: scene) { _, phase in
            if phase == .active { micDenied = AVAudioApplication.shared.recordPermission == .denied }
        }
    }

    private var header: some View {
        HStack {
            tool(.settings, "gearshape")
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                FlightPointer().fill(FlightPalette.ink).frame(width: 20, height: 20).accessibilityHidden(true)
                Text("Mobile Dive").font(.title3.weight(.bold)).tracking(-0.65)
                    .lineLimit(1).minimumScaleFactor(0.72).accessibilityAddTraits(.isHeader)
            }.padding(.trailing, 5)
            Spacer(minLength: 4)
            if guided && setup.paired && model.signedIn && model.supportStep != .offer && !model.needsPairing
                && !setup.repairSuggested
            {
                Button {
                    pendingCheck = false
                    model.dismissError()
                    completedSetup = true
                } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).frame(
                        width: 46, height: 46)
                }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: Circle())
                    .disabled(!idle).opacity(idle ? 1 : 0).accessibilityHidden(!idle)
                    .accessibilityLabel("关闭引导").accessibilityIdentifier("flight.skip")
            } else {
                tool(.help, "questionmark")
            }
        }.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
    private func tool(_ panel: Panel, _ icon: String) -> some View {
        Button {
            sheet = panel
        } label: {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(width: 46, height: 46)
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: Circle())
        .disabled(!idle).opacity(idle ? 1 : 0).accessibilityHidden(!idle)
        .accessibilityLabel(panel.rawValue)
        .accessibilityIdentifier(panel == .settings ? "flight.settings" : "flight.help")
    }
    private var orb: some View {
        let size: CGFloat = typeSize.isAccessibilitySize ? 108 : answer != nil || interrupted ? 136 : live && (said != nil || model.ask != nil) ? 116 : 187
        return FlightCloud(
            symbol: interrupted ? "exclamationmark" : nil,
            level: level, live: live, moving: !idle, paused: paused
        )
        .frame(width: size, height: size)
        .contentShape(Circle())
        .rotationEffect(.degrees(turns * 360))
        .onTapGesture {
            reset()
            withAnimation(reduced ? nil : .spring(duration: 0.7, bounce: 0.32)) { turns += 1 }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: turns)
        .modifier(FlightBob(on: idle && !interrupted && !paused))
        .padding(.bottom, 10)
    }
    private func reset() {
        guard idle else { return }
        withAnimation(reduced ? nil : .smooth(duration: 0.32)) { model.clear() }
    }

    private var headline: String {
        if setup.pairing || setup.busy { return L(setup.title) }
        switch model.phase {
        case .idle:
            if interrupted, let fault = model.fault { return L(fault.title) }
            if !setup.paired { return setup.title.isEmpty ? "用语音操控你的 iPhone" : L(setup.title) }
            if model.checked { return "控制通道已就绪" }
            if shouldCheck { return "检查 iPhone 控制通道" }
            if !model.signedIn { return "配置火山引擎" }
            if micDenied { return "麦克风已关闭" }
            return "准备就绪"
        case .waking, .connecting: return model.checking ? "正在检查控制通道" : "正在准备"
        case .sharing: return "共享你的屏幕"
        case .live: return model.ask != nil ? "允许执行此操作？" : model.userPaused ? "已暂停" : "正在聆听"
        case .testing: return "正在检查控制通道"
        case .stopping: return model.status.isEmpty ? "正在结束通话" : "正在准备"
        }
    }
    private var detail: String {
        if setup.pairing || setup.busy { return L(setup.info) }
        if interrupted { return model.fault.map { L($0.message) } ?? "" }
        if !model.status.isEmpty && model.phase != .idle { return L(model.status) }
        switch model.phase {
        case .idle:
            if !setup.paired {
                return setup.info.isEmpty
                    ? "请连接可信 Wi-Fi，配对本机以启用点击、滑动和中文输入。" : L(setup.info)
            }
            if shouldCheck { return "先确认 iOS 可以打开 App 并接收点击操作。" }
            if !model.signedIn { return "iPhone 已就绪，请配置火山引擎密钥后开始使用。" }
            if micDenied { return "请在系统设置中允许 Mobile Dive 使用麦克风。" }
            if model.checked { return "iPhone 已准备就绪，本地 VPN 已关闭。" }
            return "回到主屏幕后，直接说出你的需求即可。"
        case .sharing: return "打开麦克风，选择“共享整个屏幕”，然后轻点空白处关闭面板。"
        case .live:
            return model.userPaused
                ? "屏幕共享保持就绪，需要时点击“继续”即可。"
                : "可在灵动岛实时查看进度，长按灵动岛或回到这里可暂停/结束。"
        case .waking, .connecting: return "请保持 Mobile Dive 处于前台。"
        case .testing: return "请保持当前页面可见。"
        case .stopping: return "正在关闭麦克风和屏幕共享。"
        }
    }
    @ViewBuilder private var message: some View {
        VStack(spacing: 10) {
            if let answer {
                let long = answer.count > 140
                Text(verbatim: answer).font(long ? .body : .title2.weight(.semibold)).lineSpacing(long ? 4 : 0)
                    .multilineTextAlignment(long ? .leading : .center)
                    .textSelection(.enabled).privacySensitive()
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24).padding(.vertical, 20)
                    .flightCard()
                    .accessibilityAction(named: "清除回复", reset)
                    .accessibilityIdentifier("flight.answer")
            } else {
                Text(headline).font(.largeTitle.weight(.bold)).tracking(-1.15)
                    .accessibilityAddTraits(.isHeader)
                if let ask = model.ask, live {
                    consent(ask)
                } else if let said {
                    Text(verbatim: said).font(.title3.weight(.medium)).lineSpacing(3).privacySensitive()
                        .padding(.horizontal, 20).padding(.vertical, 16)
                        .flightCard()
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("flight.said")
                } else if settled && !model.checked && !typeSize.isAccessibilitySize {
                    Text(detail).font(.body).foregroundStyle(FlightPalette.detail)
                        .lineLimit(1).minimumScaleFactor(0.6)
                } else {
                    Text(detail).font(.body).foregroundStyle(FlightPalette.detail).lineSpacing(2)
                        .frame(maxWidth: 324).fixedSize(horizontal: false, vertical: true)
                }
                if settled && !model.checked {
                    SpeakSwitch().multilineTextAlignment(.leading).flightCard(radius: 22)
                        .frame(maxWidth: 330).padding(.top, 14)
                }
                if interrupted, let fault = model.fault {
                    FaultSteps(fault: fault).padding(.top, 10)
                    HStack(spacing: 28) {
                        FaultDetailsButton(fault: fault, report: model.report)
                        Button("关闭", action: model.dismissError)
                            .buttonStyle(FlightTextButton()).accessibilityIdentifier("flight.dismiss")
                    }
                } else if live {
                    HStack(spacing: 7) {
                        Circle().fill(model.userPaused ? Color.orange : FlightPalette.sea).frame(width: 7, height: 7)
                        Text(elapsed).font(.subheadline.weight(.semibold).monospacedDigit())
                    }.padding(.vertical, 7).padding(.horizontal, 12)
                        .foregroundStyle(model.userPaused ? Color.orange : FlightPalette.sea).background(.white.opacity(0.85), in: Capsule())
                }
            }
        }
    }

    private func consent(_ ask: OwnerAsk) -> some View {
        VStack(spacing: 14) {
            Text(verbatim: ask.text).font(.title3.weight(.medium)).lineSpacing(3).privacySensitive()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("flight.ask")
            HStack(spacing: 12) {
                Button("不允许") { model.allow(false) }.buttonStyle(FlightButton(.quiet))
                    .accessibilityIdentifier("flight.deny")
                Button("允许") { model.allow(true) }.buttonStyle(FlightButton())
                    .accessibilityIdentifier("flight.allow")
            }
        }
        .padding(18)
        .flightCard()
    }
    private var answering: some View {
        HStack(spacing: 8) {
            TextField("给豆包发文字指令", text: $draft, axis: .vertical).lineLimit(1...4)
                .focused($writing).submitLabel(.send).multilineTextAlignment(.leading)
                .onChange(of: draft) { _, text in
                    if text.hasSuffix("\n") { send() }
                }
                .padding(.leading, 18).padding(.vertical, 12)
                .accessibilityIdentifier("flight.reply")
            Button(action: send) {
                Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 38, height: 38).background(FlightPalette.action, in: Circle())
                    .frame(width: 46, height: 46).contentShape(Circle())
            }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.35 : 1)
            .accessibilityLabel("发送").accessibilityIdentifier("flight.send").padding(.trailing, 4)
        }
        .background(.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(FlightPalette.ink.opacity(0.1), lineWidth: 1))
    }

    @ViewBuilder private var action: some View {
        if live && model.ask == nil { answering }
        if live {
            HStack(spacing: 12) {
                Button(action: model.togglePause) {
                    HStack(spacing: 8) {
                        Image(systemName: model.userPaused ? "play.fill" : "pause.fill").accessibilityHidden(true)
                        Text(model.userPaused ? "继续" : "暂停")
                    }
                }
                .buttonStyle(FlightButton(model.userPaused ? .primary : .quiet))
                .accessibilityIdentifier("flight.pause")
                Button(action: model.stop) {
                    HStack(spacing: 8) {
                        Image(systemName: "stop.fill").foregroundStyle(Color(red: 1, green: 0.49, blue: 0.55)).accessibilityHidden(true)
                        Text("结束共享")
                    }
                }
                .buttonStyle(FlightButton(.primary))
                .accessibilityIdentifier("flight.stop")
            }
        } else if !idle {
            primary("取消", icon: "xmark", id: "stop", secondary: true) {
                if setup.pairing || setup.busy {
                    setup.stop()
                } else {
                    model.stop()
                }
            }.disabled(model.phase == .stopping || model.supportStep == .installing)
        } else if interrupted, let fault = model.fault, fault.fix == .appSettings {
            primary("打开系统设置", icon: "gearshape", id: "settings.open", perform: AppSettings.open)
        } else if interrupted, let fault = model.fault, fault.fix == .pair {
            primary("重新配对", icon: "link", id: "repair", perform: setup.pair)
        } else if !setup.paired {
            primary("配对本机", icon: "iphone", id: "pair", perform: setup.pair)
        } else if shouldCheck {
            primary("检查连接", icon: "checkmark.circle", id: "verify", perform: model.checkConnection)
        } else if !model.signedIn {
            primary("配置火山引擎", icon: "key.fill", id: "connect") { sheet = .doubao }
        } else if micDenied {
            primary("打开系统设置", icon: "gearshape", id: "microphone", perform: AppSettings.open)
        } else {
            Button(action: model.start) {
                Label(interrupted ? "重试" : "开始语音操控", systemImage: interrupted ? "arrow.clockwise" : "mic.fill")
            }
            .buttonStyle(FlightButton(large: true)).accessibilityIdentifier("flight.start")
        }
    }
    private func primary(
        _ name: String, icon: String, id: String, secondary: Bool = false,
        perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(
                    live ? Color(red: 1, green: 0.49, blue: 0.55) : secondary ? FlightPalette.ink : .white
                )
                .accessibilityHidden(true)
                Text(name)
            }
        }
        .buttonStyle(FlightButton(secondary && !live ? .quiet : .primary))
        .accessibilityIdentifier("flight." + id)
    }
    private var disclosure: some View {
        Group {
            if idle && !setup.paired {
                Text("配对与检查会使用临时本地 VPN，可能会短暂断开你的其他 VPN。")
            } else if idle && shouldCheck {
                Text("检查时会使用临时本地 VPN，可能会短暂断开你的其他 VPN。")
            } else if idle && !model.signedIn {
                Text("密钥仅保存在本机，直连你的火山引擎账号。")
            } else if idle && !micDenied {
                Text("豆包（火山方舟）查看屏幕，豆包语音处理识别与播报。")
            }
        }.font(.footnote).foregroundStyle(FlightPalette.detail).lineSpacing(2).frame(maxWidth: 325)
    }

    private func pressed() async {
        if live { model.stop(); return }
        afterSheet = nil
        sheet = nil
        for _ in 0..<50 where !(model.phase == .idle && UIApplication.shared.applicationState == .active) {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        guard !guided, idle, !showTest else { return }
        model.start()
    }

    private func finishSheet() {
        let action = afterSheet
        afterSheet = nil
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable,
            idle, !showTest
        else { return }
        switch action {
        case .signIn: sheet = .doubao
        case .pair: setup.pair()
        case .guide:
            model.pairingChanged()
            completedSetup = false
        case .check: model.checkConnection()
        case .test: showTest = true
        case .forget: setup.forget()
        case nil: break
        }
    }
}
