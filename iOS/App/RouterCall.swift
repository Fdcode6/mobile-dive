import CoreGraphics
import Foundation

/// A call without one live model. Streaming speech recognition listens, and a
/// fast vision model does the steps. Both run through the owner's OpenRouter
/// account. Each step sees only the newest screen, so an old one can't mislead it.
@MainActor final class RouterCall: PhoneCall {
    private let microphone = LiveVoice(rate: 16_000)
    var voice: any VoiceInput { microphone }
    private(set) var counters = [String: Int]()
    private(set) var errors = 0
    private(set) var mayRejoin = true
    let setup: RouterSetup
    /// Tests switch it during a call.
    var hands: RouterModel
    init(setup: RouterSetup) { self.setup = setup; hands = setup.fitted }

    var valid: (() -> Bool)?
    var clear: (() -> Bool)?
    var perform: ((Gesture) async throws -> Bool)?
    var onConnected: (() async throws -> Void)?
    var onAnswer: ((String) -> Void)?
    var onCue: ((String) -> Void)?
    var onChime: ((VoiceChimeKind) -> Void)?
    var onInterruptSpeech: (() -> Void)?
    var onHeard: ((String, Bool) -> Void)?
    var onWorking: ((Bool) -> Void)?
    var onStepNote: ((String) -> Void)?
    var onAsk: ((OwnerAsk) async -> Bool)?
    var onAsked: ((OwnerAsk) -> Void)?
    var onStep: ((SessionStep) -> Void)?
    var onFrame: (() -> Void)?
    var onError: ((FlightFault?) -> Void)?
    var onHangup: (() -> Void)?
    var onTrouble: ((String) -> Void)?

    private var key = ""
    private var doubao: DoubaoConfig?
    private var capture: PhoneCapture?
    private var ears: (any StreamingEars)?
    private var active = false
    private var closed = false
    private var paused = false
    private var pauseWaiters = [CheckedContinuation<Void, Never>]()
    private var now: Double { LinkBox.clock }
    var alive: Bool { active && valid?() == true }
    private let http: URLSession = {
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 20
        setup.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: setup)
    }()

    /// The app or screen in front, as FlightLive counts them.
    private var view: UInt64 = 0
    private var shown: (image: CGImage, view: UInt64, size: (Double, Double))?
    private var excused = false
    private var changedAt = 0.0, seenAt = 0.0, seen = [UInt8]()
    /// Tests with a slow camera wait longer.
    var slack = 1.0
    private var pump: Task<Void, Never>?
    private var line = CallLine()
    private var asked: (id: UUID, yes: Bool?)?

    /// Everything said and done, in words. Pictures are never kept.
    private(set) var history = [[String: Any]]()
    private var work: Task<Void, Never>?
    private var workedAt = 0.0, ignored = false, strikes = 0
    /// 唤醒词触发状态机与任务内温和插话缓冲。
    private var wakeGate = WakeWordGate()
    private var pendingSteers = [String]()
    /// 单独喊唤醒词后 350ms 无后续字则立刻秒答，不等云端 600ms 断句，大幅提升灵敏度。
    private var fastWakeTask: Task<Void, Never>?
    private var fastWakePlain = ""
    /// 2 秒内防止同一个唤醒词同时被快速通道和云端 final 重复触发两次播报。
    private var lastWakeAt = 0.0
    /// Speech that wasn't meant for it doesn't count.
    var busyAt: Double { work == nil ? workedAt : now }
    /// A request that started before the owner's pause was long enough to be sure.
    private var early: (words: String, gate: Gate)?
    private(set) var timings = [String]()
    private var quietAt = 0.0
    private var firsts = [Double](), paces = [Double](), answers = 0, requests = 0
    /// An app its owner named while still talking.
    private var ahead: (app: String, done: Task<Bool, Never>)?

    // MARK: Line

    func connect(account: GlideAccount, capture: PhoneCapture, earlier: String?) async throws {
        if setup.provider == .doubao {
            guard let config = DoubaoVault.read(), config.hasArk else { throw GlideError.account("请先配置火山方舟 API Key。") }
            self.doubao = config
            self.key = config.arkKey
        } else {
            guard let key = RouterVault.read() else { throw GlideError.account("Connect OpenRouter first.") }
            self.key = key
        }
        self.capture = capture
        history.removeAll { $0["role"] as? String == "system" }
        var greeted = false, failures = 0
        // Only listening needs a lasting line. If it drops, the work goes on.
        while !closed && (active || !greeted) {
            if paused {
                await waitWhilePaused()
                guard active, !closed else { return }
                continue
            }
            let ears: any StreamingEars
            if setup.provider == .doubao, let doubao {
                guard doubao.hasSpeech else { throw GlideError.account("请先配置豆包语音 API Key。") }
                ears = DoubaoEars(config: doubao)
            } else {
                ears = RouterEars(key: key, model: setup.ears)
            }
            self.ears = ears
            do {
                try await ears.open()
                guard !closed, !paused, (!greeted || active) else {
                    ears.close()
                    if self.ears === ears { self.ears = nil }
                    continue
                }
                failures = 0
                microphone.send = { [weak ears] in ears?.send($0) }
                if !greeted {
                    greeted = true
                    active = true
                    warm()
                    pump = Task { [weak self] in
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(20))
                            await self?.follow()
                        }
                    }
                    try await onConnected?()
                } else {
                    microphone.enabled = !paused
                }
                while let words = try await ears.next() {
                    guard active, !closed else { return }
                    if !paused { listen(words) }
                }
            } catch {
                ears.close()
                if self.ears === ears { self.ears = nil }
                if closed || (!active && greeted) { return }
                if paused, active { failures = 0; continue }
                if error is CancellationError || error is GlideError { throw error }
                failures += 1
                errors += 1
                if let fault = error as? FlightFault {
                    if !greeted || failures > 4 { mayRejoin = ears.mayRetry; throw fault }
                } else if !greeted, failures > 1 {
                    let by = setup.provider.label
                    throw FlightFault.service(setup.provider == .doubao ? "无法连接到火山引擎语音服务。" : "Couldn’t reach OpenRouter.", by: by)
                }
                onTrouble?("ears \(failures) \((error as NSError).code)")
                try await Task.sleep(for: .milliseconds(200 * failures * failures))
            }
        }
    }

    private func waitWhilePaused() async {
        guard paused, active else { return }
        await withCheckedContinuation { pauseWaiters.append($0) }
    }
    private func wakePauseWaiters() {
        let waiters = pauseWaiters
        pauseWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    func close() {
        closed = true
        active = false
        paused = false
        wakePauseWaiters()
        microphone.stop()
        pump?.cancel(); pump = nil
        work?.cancel(); work = nil
        fastWakeTask?.cancel(); fastWakeTask = nil
        fastWakePlain = ""
        early?.gate.shut(); early = nil
        ears?.close(); ears = nil
        capture = nil
        shown = nil
        http.invalidateAndCancel()
        if requests > 0 {
            RouterTally.last = RouterTally(model: hands.name, requests: requests, steps: answers, first: RouterTally.middle(firsts), each: RouterTally.middle(paces), dollars: spent)
            requests = 0
        }
    }
    func resume(after previous: any PhoneCall) { history = (previous as? RouterCall)?.history ?? [] }

    // MARK: From FlightLive

    func arm() {
        guard alive, !paused else { return }
        microphone.enabled = true
        // 推荐模式下，刚启动连接好时自动打开首轮 12 秒倾听窗（开场播报完直接说首条指令即可）。
        if VoiceTriggerChoice.mode == .wakeFollowUp {
            wakeGate.openFollowUp(at: now, duration: VoiceTriggerChoice.followUpSeconds + 2.5)
        } else {
            wakeGate.closeFollowUp()
        }
    }
    func setPaused(_ value: Bool) {
        guard value != paused else { return }
        paused = value
        if paused {
            microphone.enabled = false
            microphone.send = nil
            work?.cancel(); work = nil
            pendingSteers.removeAll()
            fastWakeTask?.cancel(); fastWakeTask = nil
            fastWakePlain = ""
            early?.gate.shut(); early = nil
            ahead?.done.cancel(); ahead = nil
            quick = ""
            wakeGate.closeFollowUp()
            let current = ears
            ears = nil
            current?.close()
        } else {
            workedAt = now
            wakePauseWaiters()
            if alive, ears != nil { microphone.enabled = true }
            if VoiceTriggerChoice.mode == .wakeFollowUp {
                wakeGate.openFollowUp(at: now, duration: VoiceTriggerChoice.followUpSeconds)
            }
        }
    }
    func changeView(_ revision: UInt64, after time: Double) { view = revision }
    func fence() {}
    func noteSpoken(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let duration = DoubaoEcho.containsCJK(clean) ? Double(clean.count) * 0.30 : 0.5 * Double(Self.words(clean).count)
        spoken.append((clean, now + 5 + duration))
    }
    func say(_ text: String) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard active, !paused, !words.isEmpty, words.utf8.count <= 4000 else { return false }
        quietAt = now
        begin(words, gate: Gate(open: true))
        return true
    }
    func answer(_ id: UUID, _ yes: Bool) {
        guard asked?.id == id, asked?.yes == nil else { return }
        asked?.yes = yes
    }

    // MARK: Listening

    private func listen(_ heard: EarsWords) {
        guard !paused else { return }
        let words = heard.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        let mode = VoiceTriggerChoice.mode
        let wakeWord = VoiceTriggerChoice.wakeWord
        let isWorking = work != nil && early == nil
        // 每条语音包只做一次唤醒词扫描，结果透传给回声、打断与路由，零重复计算。
        let hit = WakeWordMatcher.matchAnywhere(words, wakeWord: wakeWord)
        if !hit.matched && echoes(words) {
            if heard.final { counters["echo", default: 0] += 1; early?.gate.shut(); early = nil }
            return
        }

        if !heard.final {
            fastWakeTask?.cancel(); fastWakeTask = nil
            // 仅在满足唤醒/追问条件且非单字杂音时打断正在播放的语音，避免外放漏音误掐播报。
            if wakeGate.shouldInterruptSpeech(words, mode: mode, wakeWord: wakeWord, isWorking: isWorking, now: now, precomputedHit: hit) {
                onInterruptSpeech?()
            }
            // 若用户只喊了唤醒词且停顿 350ms，立刻本地秒答，不等云端 final 帧。
            if mode != .freeTalk, hit.matched, WakeWordMatcher.isWakeOnlyRemainder(hit.remainder) {
                let capturedPlain = Self.plain(words)
                if fastWakePlain != capturedPlain && now - lastWakeAt >= 2.0 {
                    fastWakeTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(350))
                        guard let self, !Task.isCancelled, !self.paused, self.active else { return }
                        self.fastWakePlain = capturedPlain
                        self.handleWakeOnly(wasWorking: self.work != nil && self.early == nil)
                    }
                }
                return
            }
            // 若用户在追问窗开启期间已经开始说话，自动续期追问窗，防止说完定稿前窗口过期卡在「识别中...」。
            if !isWorking && wakeGate.isFollowUpOpen(at: now) {
                wakeGate.extendFollowUpWhileSpeaking(at: now)
            }
            let canShowDraft = mode == .freeTalk || (hit.matched && !hit.remainder.isEmpty) || (!hit.matched && !isWorking && wakeGate.isFollowUpOpen(at: now))
            if canShowDraft {
                onHeard?(hit.matched ? hit.remainder : words, false)
            }
            // 仅在允许抢跑的条件下做预开 App / 提前推理（干活中不抢跑，避免误打断当前任务）。
            guard !isWorking else { return }
            let candidate: String?
            switch mode {
            case .freeTalk:
                candidate = hit.matched ? hit.remainder : words
            case .wakeFollowUp, .wakeStrict:
                if hit.matched {
                    candidate = hit.remainder.isEmpty ? nil : hit.remainder
                } else if wakeGate.isFollowUpOpen(at: now) {
                    candidate = words
                } else {
                    candidate = nil
                }
            }
            guard let cleanDraft = candidate, !cleanDraft.isEmpty, !WakeWordMatcher.isTrivialNoise(cleanDraft) else { return }
            if work == nil || early != nil, Self.plain(early?.words ?? "") != Self.plain(cleanDraft) {
                if let early { early.gate.shut(); self.early = nil; work?.cancel(); work = nil }
                if ahead == nil, work == nil, setup.eager, let app = PhoneMove.opening(cleanDraft) { open(ahead: app) }
                guard setup.eager, heard.finished >= 0.55, quick != Self.plain(cleanDraft) else { return }
                quietAt = microphone.lastLoud
                if instantly(cleanDraft) { quick = Self.plain(cleanDraft); return }
                let gate = Gate(open: false)
                early = (cleanDraft, gate)
                begin(cleanDraft, gate: gate, keep: true)
            }
            return
        }

        // 已定稿（final）语音：交由唤醒词指令状态机统一裁决。
        fastWakeTask?.cancel(); fastWakeTask = nil
        let alreadyFastWoke = !fastWakePlain.isEmpty && fastWakePlain == Self.plain(words)
        fastWakePlain = ""
        defer { ahead = nil }
        let decision = wakeGate.routeFinal(words, mode: mode, wakeWord: wakeWord, isWorking: isWorking, now: now, precomputedHit: hit)
        switch decision {
        case .ignore:
            counters["ignored-standby", default: 0] += 1
            early?.gate.shut(); early = nil
            // 清理任何可能残留的「识别中...」草稿气泡。
            onHeard?("", true)
            return

        case .wakeOnly:
            if alreadyFastWoke { return }
            handleWakeOnly(wasWorking: isWorking)
            return

        case .stopTask:
            counters["stopped-by-voice", default: 0] += 1
            onInterruptSpeech?()
            work?.cancel(); work = nil
            pendingSteers.removeAll()
            early?.gate.shut(); early = nil
            ahead?.done.cancel()
            quick = ""
            onChime?(.stop)
            onHeard?(words, true)
            let stopClip = VoicePacks.pick(.stop)
            noteSpoken(stopClip.text)
            onAnswer?(stopClip.text)
            return

        case .steerCommand(let steer):
            // 剥离唤醒词后的残余内容若命中 AI 自身播报回声（如“好马上”），直接丢弃不触发插话。
            if echoes(steer) {
                counters["echo", default: 0] += 1
                onHeard?("", true)
                return
            }
            counters["steered", default: 0] += 1
            onInterruptSpeech?()
            onChime?(.ack)
            onHeard?(steer, true)
            pendingSteers.append(steer)
            onStepNote?("已收到补充指引…")
            let steerClip = VoicePacks.pick(.steer)
            noteSpoken(steerClip.text)
            onCue?(steerClip.text)
            return

        case .startCommand(let command):
            // 剥离唤醒词后的残余内容若命中 AI 自身播报回声（如“好马上”），直接忽略不执行。
            if echoes(command) {
                counters["echo", default: 0] += 1
                onHeard?("", true)
                return
            }
            counters["heard", default: 0] += 1
            onInterruptSpeech?()
            onChime?(.ack)
            onHeard?(command, true)
            #if DEBUG
            timings.append("words \(command)")
            #endif
            quietAt = microphone.lastLoud
            timings.append(String(format: "heard %.2fs after the voice stopped%@", now - quietAt, early?.words == command ? ", already thinking" : ""))
            if !quick.isEmpty, quick == Self.plain(command) {
                quick = ""
            } else if let early, Self.plain(early.words) == Self.plain(command) {
                self.early = nil
                line.moved()
                speakStartAck()
                early.gate.pass()
            } else {
                quick = ""
                early?.gate.shut(); early = nil
                if !instantly(command) {
                    speakStartAck()
                    begin(command, gate: Gate(open: true))
                }
            }
        }
    }

    private func handleWakeOnly(wasWorking: Bool) {
        // 2 秒防抖冷却：杜绝快速唤醒与云端 final 先后重复播放两次“在呢，请说”。
        guard now - lastWakeAt >= 2.0 else { return }
        lastWakeAt = now
        counters["wake", default: 0] += 1
        onInterruptSpeech?()
        onHeard?("", true)
        if wasWorking {
            work?.cancel(); work = nil
            pendingSteers.removeAll()
            early?.gate.shut(); early = nil
            ahead?.done.cancel()
        }
        onChime?(.wake)
        let clip = VoicePacks.pick(.wake)
        let reply = wasWorking ? "在呢，已停下，请说" : clip.text
        noteSpoken(reply)
        onCue?(reply)
        wakeGate.openFollowUp(at: now, duration: VoiceTriggerChoice.wakePromptSeconds + 1.8)
    }
    /// Replies are read out loud, and the shared microphone hears them too.
    private var spoken = [(text: String, until: Double)]()
    private func echoes(_ heard: String) -> Bool {
        spoken.removeAll { $0.until < now }
        return spoken.contains { DoubaoEcho.matches(heard: heard, spoken: $0.text) }
    }
    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    private static func plain(_ text: String) -> String { String(text.lowercased().filter { $0.isLetter || $0.isNumber }) }

    private func begin(_ words: String, gate: Gate, keep: Bool = false) {
        if !keep { early = nil }
        work?.cancel()
        let before = work
        work = Task { [weak self] in
            await before?.value
            guard !Task.isCancelled else { return }
            guard let self else { return }
            ignored = false
            onWorking?(true)
            onStepNote?(setup.provider == .doubao ? "正在理解任务…" : "Working…")
            defer { onWorking?(false) }
            await serve(words, gate: gate)
            if !Task.isCancelled, !ignored { workedAt = now }
            if !Task.isCancelled { work = nil }
        }
    }

    /// "In Safari, look up…" can open Safari before the sentence ends. Opening
    /// an app changes nothing, and a name that isn't an app does nothing.
    private func open(ahead app: String) {
        counters["ahead", default: 0] += 1
        let started = now
        ahead = (app, Task { [weak self] in
            let ok = await self?.deliver([.open(app)]) == true
            if let self { timings.append(String(format: "opened %@ while listening: %@ after %.2fs", app, ok ? "yes" : "no", now - started)) }
            return ok
        })
    }
    /// 收到多步指令准备执行时，立刻用内置 Vivi 2.0 预生成语音 0ms 秒回确认（仅豆包中文链路启用）。
    private func speakStartAck() {
        guard setup.provider == .doubao else { return }
        let clip = VoicePacks.pick(.ack)
        noteSpoken(clip.text)
        onCue?(clip.text)
    }

    private static func instantSummary(for gesture: Gesture, chinese: Bool) -> String {
        switch gesture {
        case .open(let app):
            return chinese ? "已帮你打开\(app)。" : "Opened \(app)."
        case .home:
            return chinese ? "已回到主屏幕。" : "Returned to the Home Screen."
        case .volumeUp:
            return chinese ? "已调大音量。" : "Turned the volume up."
        case .volumeDown:
            return chinese ? "已调小音量。" : "Turned the volume down."
        case .drag(let x1, let y1, let x2, let y2, _):
            if x1 < 0.05 && x2 > 0.4 {
                return chinese ? "已返回上一页。" : "Went back."
            }
            return y2 < y1 ? (chinese ? "已向下滑动。" : "Scrolled down.") : (chinese ? "已向上滑动。" : "Scrolled up.")
        default:
            return chinese ? "已完成操作。" : "Done."
        }
    }

    /// "Open Maps" or "go home" needs no model. Only a whole sentence counts.
    private func instantly(_ words: String) -> Bool {
        guard setup.instant, let gesture = PhoneMove.instant(words) else { return false }
        counters["instant", default: 0] += 1
        let started = now
        let chinese = setup.provider == .doubao
        work?.cancel()
        let before = work
        work = Task { [weak self] in
            await before?.value
            guard let self, !Task.isCancelled else { return }
            onWorking?(true)
            onStepNote?("快捷执行中…")
            defer { onWorking?(false) }
            let ok = await deliver([gesture])
            timings.append(String(format: "instant %@ %.2fs after the voice, took %.2fs", ok ? "done" : "failed", started - quietAt, now - started))
            if ok {
                let doneText = Self.instantSummary(for: gesture, chinese: chinese)
                history.append(["role": "user", "content": chinese ? "用户指令：\(words)\n（已快捷完成该动作。）" : "The owner says: " + words + "\n(Mobile Dive already did that by itself.)"])
                history.append(["role": "assistant", "content": doneText])
                onStep?(.success)
                tell(doneText)
            } else if !Task.isCancelled {
                speakStartAck()
                await serve(words, gate: Gate(open: true))
            }
            if !Task.isCancelled { workedAt = now; work = nil }
        }
        return true
    }
    private var quick = ""

    // MARK: Working

    private struct Step { var id = ""; var name = ""; var arguments = ""; var done = false }
    private struct Outcome {
        let step: Step
        let ok: Bool
        let note: String
        var actionDetail: String = ""
        var thought: String? = nil
        var replyText: String? = nil
        var tapPoint: CGPoint? = nil
        var typedText: String? = nil
        var openedApp: String? = nil
    }

    private func currentScreenInfo() -> (formFactor: DeviceFormFactor, sizeText: String) {
        let folds = capture?.pose?.folds == true
        let width: Double
        let height: Double
        if let frame = capture?.latestFrame {
            width = Double(frame.width)
            height = Double(frame.height)
        } else if let shown {
            width = shown.size.0
            height = shown.size.1
        } else {
            width = 0
            height = 0
        }
        let formFactor = DeviceFormFactor.detect(folds: folds, size: (width, height))
        let sizeText = (width > 0 && height > 0) ? "\(Int(width))×\(Int(height))\(width > height ? " 横屏" : " 竖屏")" : ""
        return (formFactor, sizeText)
    }

    private func serve(_ words: String, gate: Gate) async {
        if quietAt == 0 { quietAt = now }
        let chinese = setup.provider == .doubao
        let maxSteps = 28
        var guardState = OperationGuard(maxSteps: maxSteps)

        let screenInfo = currentScreenInfo()
        let formFactor = screenInfo.formFactor
        let retrievedExperiences = chinese ? ExperienceStore.shared.retrieve(for: words, formFactor: formFactor, limit: 3) : []
        let experiencesBlock = ExperienceStore.formattedBlock(retrievedExperiences)
        let logRunID: UUID? = chinese
            ? ExecutionLogStore.shared.startRun(
                command: words,
                modelName: "\(hands.name)\(setup.fast && hands.supportsDoubaoFast ? " · 高速" : "")",
                formFactor: formFactor,
                screenSizeText: screenInfo.sizeText,
                retrievedExperiences: retrievedExperiences.map(\.compactLine)
            )
            : nil

        let memoryBlock = UserMemory.formattedBlock()
        let preopenHint = ahead?.app
        // 与内置“收到，马上处理”语音确认和预开 App 并行跑极速纯文本规划师（2.0 Mini Fast ~0.4s），几乎零额外体感延迟。
        let plannerTask: Task<TaskPlan?, Never>? = (chinese && TaskPlanner.shouldPlan(words))
            ? Task { [setup, key, http] in
                await TaskPlanner.plan(
                    words: words,
                    userMemory: memoryBlock,
                    preopenedApp: preopenHint,
                    experiencesBlock: experiencesBlock,
                    formFactor: formFactor,
                    setup: setup,
                    apiKey: key,
                    session: http
                )
            }
            : nil
        defer { plannerTask?.cancel() }

        var preopenedApp: String? = nil
        if let ahead, await ahead.done.value { preopenedApp = ahead.app }
        let taskPlan = await plannerTask?.value
        guard active, !Task.isCancelled else {
            if let logRunID {
                ExecutionLogStore.shared.finishRun(runID: logRunID, status: .cancelled, finalReply: "任务在规划阶段被中断")
            }
            return
        }
        if let taskPlan {
            counters["planned", default: 0] += 1
            timings.append(String(format: "plan %.2fs: %@", taskPlan.elapsedSeconds, taskPlan.criteriaSummary))
            onStepNote?("验收标准：\(taskPlan.criteriaSummary)")
            if let logRunID {
                ExecutionLogStore.shared.updatePlan(runID: logRunID, brief: taskPlan.brief, elapsed: taskPlan.elapsedSeconds)
            }
        }

        let requestText: String
        if chinese {
            var blocks = [String]()
            if let memoryBlock { blocks.append(memoryBlock) }
            if let experiencesBlock { blocks.append(experiencesBlock) }
            let preopenLine = preopenedApp.map { "\n（你在用户说话时已经预先打开了 \($0)。）" } ?? ""
            blocks.append("用户指令：" + words + preopenLine)
            if let taskPlan {
                blocks.append("【任务简报与交付验收单】\n" + taskPlan.brief)
            }
            requestText = blocks.joined(separator: "\n\n")
        } else {
            let opened = preopenedApp.map { "\n(You already opened \($0) while they were talking.)" } ?? ""
            var blocks = [String]()
            if let memoryBlock { blocks.append(memoryBlock) }
            blocks.append("The owner says: " + words + opened)
            requestText = blocks.joined(separator: "\n\n")
        }
        let request: [String: Any] = ["role": "user", "content": requestText]
        var before = 0.0
        var kept = false, finished = false
        var logFinalized = false
        var loggedSteps = [ExecutionLogStep]()
        var allSteers = [String]()
        var hadFriction = false
        var lastSpokenReply = ""

        func finalizeRun(succeeded: Bool, status: ExecutionLogRun.Status, finalReply: String, closeoutReason: String? = nil) {
            guard !logFinalized else { return }
            logFinalized = true
            if let logRunID {
                ExecutionLogStore.shared.finishRun(runID: logRunID, status: status, finalReply: finalReply, closeoutReason: closeoutReason)
            }
            guard chinese else { return }
            if !retrievedExperiences.isEmpty {
                ExperienceStore.shared.recordOutcome(ids: retrievedExperiences.map(\.id), succeeded: succeeded)
            }
            guard ExperienceStore.autoLearnEnabled else {
                if let logRunID { ExecutionLogStore.shared.setReflectionNote(runID: logRunID, note: "自动学习已关闭，跳过复盘") }
                return
            }
            let trajectory = ExperienceReflector.TaskTrajectory(
                command: words,
                steers: allSteers,
                formFactor: formFactor,
                succeeded: succeeded,
                hadFriction: hadFriction,
                closeoutReason: closeoutReason,
                finalReply: finalReply,
                steps: loggedSteps
            )
            guard ExperienceReflector.shouldReflect(trajectory) else {
                if let logRunID { ExecutionLogStore.shared.setReflectionNote(runID: logRunID, note: "过程顺利无摩擦，无需新增经验") }
                return
            }
            let existingSnapshot = retrievedExperiences
            let setupCopy = setup
            let keyCopy = key
            let sessionCopy = http
            if let logRunID {
                ExecutionLogStore.shared.setReflectionNote(runID: logRunID, note: "后台复盘提炼中…")
            }
            Task {
                let draft = await ExperienceReflector.reflect(
                    trajectory: trajectory,
                    existing: existingSnapshot,
                    setup: setupCopy,
                    apiKey: keyCopy,
                    session: sessionCopy
                )
                await MainActor.run {
                    guard let draft else {
                        if let logRunID {
                            ExecutionLogStore.shared.setReflectionNote(runID: logRunID, note: "复盘判定无需新增可复用经验")
                        }
                        return
                    }
                    let result = ExperienceStore.shared.upsert(
                        scope: draft.scope,
                        formFactor: draft.formFactor,
                        trigger: draft.trigger,
                        lesson: draft.lesson,
                        source: draft.source
                    )
                    if let logRunID {
                        let verb = result.merged ? "已更新经验" : "已沉淀新经验"
                        ExecutionLogStore.shared.setReflectionNote(runID: logRunID, note: "\(verb)：\(result.item.compactLine)")
                    }
                }
            }
        }

        defer {
            // A request the owner talked over is closed, so it isn't taken up again.
            if kept, !finished {
                history.append(["role": "assistant", "content": chinese ? "用户发出了新指令，我已中断当前步骤。" : "I stopped there, because the owner said something new."])
            }
            if !logFinalized, let logRunID {
                ExecutionLogStore.shared.finishRun(runID: logRunID, status: .cancelled, finalReply: lastSpokenReply.isEmpty ? "任务已被中断或停止" : lastSpokenReply)
            }
        }
        func keep() { if !kept { kept = true; history.append(request) } }
        var talked = false
        var actedAt: Double?, restarts = 0
        var pendingWarnings = [String]()
        var pendingMissedTap: CGPoint? = nil
        var closeoutReason: String? = nil
        var boostConsumedTurn = -1
        var boostActive = false
        var activeGoal = words
        var activeCriteria = taskPlan?.criteriaSummary ?? ""

        for turn in 0..<maxSteps {
            guard active, !Task.isCancelled else { return }
            // 处理用户在干活中途发出的温和插话（Steer），顺着当前上下文继续做而非暴力砍掉重来。
            if !pendingSteers.isEmpty {
                let steers = pendingSteers
                pendingSteers.removeAll()
                allSteers.append(contentsOf: steers)
                let joined = steers.joined(separator: "；")
                if let logRunID { ExecutionLogStore.shared.appendSteer(runID: logRunID, text: joined) }
                keep()
                history.append(["role": "user", "content": chinese ? "【用户中途补充指令】\(joined)" : "User follow-up while working: \(joined)"])
                activeGoal = "\(words)（补充：\(joined)）"
                if !activeCriteria.isEmpty {
                    activeCriteria += "；补充：\(joined)"
                }
                guardState.resetStuckForSteer()
                pendingWarnings = []
                pendingMissedTap = nil
                restarts = 0
            }
            // After one start-over the screen has to rest, or a long animation
            // would cost a request for every frame.
            if turn > 0 || now - changedAt < 0.13 { await settle(since: changedAt - 0.001, least: 0, most: restarts > 0 ? 1.2 : 0.35, rest: restarts > 0 ? 0.20 : 0.10) }
            if turn == 0, !seen.isEmpty { guardState.observeInitialScreen(seen) }
            if restarts == 0, let progressNotice = guardState.progressCheck(turn: turn) {
                pendingWarnings.append(progressNotice)
            }
            if boostConsumedTurn != turn {
                boostConsumedTurn = turn
                boostActive = guardState.consumeBoost()
            }
            guard let picture = await picture(
                after: actedAt,
                turn: turn,
                maxSteps: maxSteps,
                goal: activeGoal,
                criteria: activeCriteria,
                warnings: pendingWarnings,
                missedTap: pendingMissedTap,
                chinese: chinese
            ) else { try? await Task.sleep(for: .milliseconds(100)); continue }
            let beforeOutline = seen
            let asked = now
            var steps = [Step](), outcomes = [Outcome](), text = "", first = 0.0
            var moved = 0.0, jumped = false, patience = 0.0, over = false
            func act(_ index: Int) async -> Bool {
                guard !steps[index].done else { return true }
                steps[index].done = true
                if first == 0 { first = now; answers += 1 }
                // Nothing touches the phone until the owner has really finished.
                guard await gate.wait(), active, !Task.isCancelled else { return false }
                keep()
                let step = steps[index]
                if outcomes.contains(where: { !$0.ok }) || jumped {
                    outcomes.append(Outcome(step: step, ok: false, note: chinese ? "暂未执行，请先查看最新屏幕画面。" : "Not done yet. Look at the new screen first."))
                    return true
                }
                let result = await carryOut(step, words: words, first: index == 0, moved: &moved, jumped: &jumped, patience: &patience, over: &over)
                guard !Task.isCancelled else { return false }
                outcomes.append(result)
                return true
            }
            do {
                onStepNote?(restarts > 0 ? "画面变动，重看…" : (boostActive ? "深度思考破局中…" : "第 \(turn + 1) 步思考中…"))
                for try await piece in try ask(history + (kept ? [] : [request]) + [picture], watch: restarts == 0, boostThinking: boostActive, allowTools: true) {
                    if let words = piece.text { text += words }
                    for call in piece.calls {
                        while steps.count <= call.index { steps.append(Step()) }
                        // A new step means the one before is complete.
                        for index in 0..<call.index { guard await act(index) else { return } }
                        if let id = call.id, !id.isEmpty { steps[call.index].id = id }
                        steps[call.index].name += call.name ?? ""
                        steps[call.index].arguments += call.arguments ?? ""
                        if steps[call.index].arguments.hasSuffix("}"),
                           (try? JSONSerialization.jsonObject(with: Data(steps[call.index].arguments.utf8))) != nil {
                            guard await act(call.index) else { return }
                        }
                    }
                }
                for index in steps.indices { guard await act(index) else { return } }
            } catch is CancellationError { return } catch is Moved {
                // The screen went on changing after the picture. Nothing was done yet.
                restarts += 1
                counters["restarted", default: 0] += 1
                actedAt = nil
                continue
            } catch {
                guard active, !Task.isCancelled else { return }
                errors += 1
                strikes += 1
                counters["hands-failed", default: 0] += 1
                let refusal = error as? Refusal
                onTrouble?("hands \(refusal?.status ?? (error as NSError).code)")
                // Worth asking again. A refused key or used-up credit isn't.
                if let refusal, [401, 402, 403].contains(refusal.status) || strikes > 8 {
                    if !talked { tell(chinese ? "抱歉，服务连接异常，这次操作未能完成。" : "The service failed, so I couldn't finish.") }
                    mayRejoin = false; onError?(refusal.fault); return
                }
                try? await Task.sleep(for: .milliseconds(300))
                if steps.isEmpty { continue }
            }
            restarts = 0
            strikes = 0
            guard await gate.wait(), active, !Task.isCancelled else { return }
            keep()
            let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
            timings.append(String(format: "%@: asked %.2fs after the voice, first step %.2fs, all %.2fs", steps.isEmpty ? "words" : steps.map(\.name).joined(separator: "+"),
                                  asked - quietAt, (first == 0 ? now : first) - asked, now - asked))
            if timings.count > 200 { timings.removeFirst(100) }
            if turn == 0 { requests += 1; firsts.append((first == 0 ? now : first) - quietAt) } else if before > 0 { paces.append((first == 0 ? now : first) - before) }
            before = first == 0 ? now : first
            if steps.isEmpty {
                // Plain words are an answer too. Ensure every completed task gives a clear spoken reply.
                let replyText = said.isEmpty ? (chinese ? VoicePacks.pick(.done).text : "Done.") : said
                lastSpokenReply = replyText
                history.append(["role": "assistant", "content": replyText])
                if !talked { tell(replyText) }
                finished = true
                finalizeRun(succeeded: true, status: .succeeded, finalReply: replyText)
                return
            }
            history.append(["role": "assistant", "content": said, "tool_calls": steps.map {
                ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments.isEmpty ? "{}" : $0.arguments]] as [String: Any]
            }])
            var primaryLogStepID: UUID? = nil
            for outcome in outcomes {
                if outcome.step.name == "reply" {
                    talked = true
                    if let r = outcome.replyText { lastSpokenReply = r }
                }
                if !outcome.ok { hadFriction = true }
                let logStep = ExecutionLogStep(
                    index: loggedSteps.count + 1,
                    action: outcome.step.name,
                    detail: outcome.actionDetail.isEmpty ? outcome.step.name : outcome.actionDetail,
                    thought: outcome.thought,
                    ok: outcome.ok,
                    toolNote: outcome.note.isEmpty ? nil : outcome.note,
                    boosted: boostActive
                )
                loggedSteps.append(logStep)
                if let logRunID {
                    ExecutionLogStore.shared.appendStep(runID: logRunID, step: logStep)
                }
                if OperationGuard.screenActionNames.contains(outcome.step.name) || primaryLogStepID == nil {
                    primaryLogStepID = logStep.id
                }
                let prefix = chinese ? (outcome.ok ? "成功。" : "失败。") : (outcome.ok ? "ok. " : "failed. ")
                history.append(["role": "tool", "tool_call_id": outcome.step.id, "content": prefix + outcome.note])
            }
            if history.count > 160 { trim() }
            // An answer ends the request. A word on the way, sent with other steps, doesn't.
            if over, moved == 0 {
                finished = true
                finalizeRun(succeeded: !ignored, status: ignored ? .cancelled : .succeeded, finalReply: lastSpokenReply)
                return
            }
            if moved > 0 {
                onStep?(outcomes.allSatisfy(\.ok) ? .success : .failed)
                // The model needs about a second, and a screen that is still moving
                // starts it over. So ask early rather than wait for certainty.
                await settle(since: moved, least: jumped ? 0.3 : 0.12, most: jumped ? 2.2 : 1.2)
            }
            if patience > 0 { await change(within: patience) }
            actedAt = moved > 0 ? moved : nil

            // 守卫判定：结合前后画面轮廓与执行结果，生成下一步纠偏建议 / 红圈 / 升档决策
            let primary = outcomes.last(where: { OperationGuard.screenActionNames.contains($0.step.name) }) ?? outcomes.last
            if let primary {
                let screenChanged = (moved > 0 && changedAt >= moved) || (!beforeOutline.isEmpty && !seen.isEmpty && ScreenPatch.differs(beforeOutline, seen))
                let report = guardState.recordStep(
                    actionName: primary.step.name,
                    tapPoint: primary.tapPoint,
                    typedText: primary.typedText,
                    toolSucceeded: primary.ok,
                    screenChanged: screenChanged,
                    afterOutline: seen
                )
                if !screenChanged || !report.warnings.isEmpty || report.shouldCloseout || report.missedTap != nil {
                    hadFriction = true
                }
                if let stepID = primaryLogStepID {
                    if let idx = loggedSteps.lastIndex(where: { $0.id == stepID }) {
                        loggedSteps[idx].screenChanged = screenChanged
                        loggedSteps[idx].warnings.append(contentsOf: report.warnings)
                    }
                    if let logRunID {
                        ExecutionLogStore.shared.updateStepFeedback(runID: logRunID, stepID: stepID, screenChanged: screenChanged, warnings: report.warnings)
                    }
                }
                pendingWarnings = report.warnings
                pendingMissedTap = report.missedTap
                if report.shouldCloseout {
                    closeoutReason = report.closeoutReason
                    break
                }
            } else {
                pendingWarnings = []
                pendingMissedTap = nil
            }
        }

        // 收尾回合：达到步数上限或守卫安全网叫停，强制输出已查到的中文结果摘要
        guard active, !Task.isCancelled else { return }
        finished = true
        let finalReason = closeoutReason ?? "已达到单次任务步数上限（\(maxSteps) 步）"
        let closeoutReply = await closeout(
            words: words,
            reason: finalReason,
            chinese: chinese
        )
        finalizeRun(succeeded: false, status: .closeout, finalReply: closeoutReply, closeoutReason: finalReason)
    }

    /// 任务到达上限或守卫叫停后的纯文字收尾：禁止再点按屏幕，把已经看到的内容汇总汇报给用户。
    private func closeout(words: String, reason: String, chinese: Bool) async -> String {
        onStepNote?("正在整理已有结果…")
        let fallback = chinese ? "本轮任务暂未完全完成（\(reason)），已停止继续操作。" : "Stopped after reaching the limit (\(reason))."
        let prompt = chinese
            ? "【本轮任务收尾】本轮指令为「\(words)」。因\(reason)，现已停止继续操作手机。请只针对本轮任务用简洁中文回复用户（不要复述之前已完成的历史任务）：1) 说明本轮已经完成或已看到的信息；2) 简要说明卡在哪一步。不要尝试调用任何工具。"
            : "Task stopped (\(reason)) for request '\(words)'. Reply concisely in plain text about this current request only (do not repeat earlier finished tasks). Do not call tools."
        var message: [String: Any] = ["role": "user", "content": prompt]
        if let capture, let image = capture.latestFrame, ScreenFrame.hasContrast(image) {
            let side = setup.tuning.side ?? 1024
            if let photo = await Task.detached(priority: .userInitiated, operation: { ScreenPatch.photo(image, tall: side) }).value {
                message = ["role": "user", "content": [
                    ["type": "text", "text": prompt],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + photo.data.base64EncodedString()]],
                ] as [[String: Any]]]
            }
        }
        var summary = ""
        do {
            for try await piece in try ask(history + [message], watch: false, boostThinking: false, allowTools: false) {
                if let chunk = piece.text { summary += chunk }
            }
        } catch {
            // 收尾网络异常时退回清晰中文兜底提示
        }
        let finalReply = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let spokenReply = finalReply.isEmpty ? fallback : finalReply
        history.append(["role": "assistant", "content": spokenReply])
        if history.count > 160 { trim() }
        tell(spokenReply)
        return spokenReply
    }
    /// Old requests go first, and a result never without its step.
    private func trim() {
        var rest = Array(history.suffix(90))
        while let first = rest.first, first["role"] as? String != "user" { rest.removeFirst() }
        history = rest
    }
    private func tell(_ words: String) {
        line.said(words, question: words.hasSuffix("?"))
        if SpeechChoice.aloud { noteSpoken(words) }
        // 推荐模式下，每次 AI 汇报完后自动开启 12 秒连续追问窗（扣除本次播报预计时长，保证听完后有完整 12 秒可追问）。
        if VoiceTriggerChoice.mode == .wakeFollowUp {
            let speakDur = SpeechChoice.aloud
                ? min(18.0, DoubaoEcho.containsCJK(words) ? Double(words.count) * 0.28 : 0.45 * Double(Self.words(words).count))
                : 0
            wakeGate.openFollowUp(at: now, duration: VoiceTriggerChoice.followUpSeconds + speakDur + 1.0)
        }
        onAnswer?(String(words.prefix(2048)))
    }

    private func carryOut(_ step: Step, words: String, first: Bool, moved: inout Double, jumped: inout Bool, patience: inout Double, over: inout Bool) async -> Outcome {
        let known = ["tap", "scroll", "type_text", "open_app", "press", "drag", "long_press", "pinch", "wait", "reply", "confirm", "hang_up", "ignore"].contains(step.name)
        counters[known ? step.name : "other", default: 0] += 1
        let thoughtNote = PhoneMove.thought(from: step.arguments)
        func outcome(_ ok: Bool, _ note: String = "", detail: String = "", replyText: String? = nil, tap: CGPoint? = nil, typed: String? = nil, opened: String? = nil) -> Outcome {
            Outcome(step: step, ok: ok, note: note, actionDetail: detail.isEmpty ? step.name : detail, thought: thoughtNote, replyText: replyText, tapPoint: tap, typedText: typed, openedApp: opened)
        }
        let parsedArgs = (try? JSONSerialization.jsonObject(with: Data((step.arguments.isEmpty ? "{}" : step.arguments).utf8))) as? [String: Any]
        let typedArg = (parsedArgs?["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let openedArg = (parsedArgs?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        #if DEBUG
        if let thoughtNote {
            timings.append("thought \(step.name): \(thoughtNote)")
        }
        #endif
        func stepLabel(_ base: String) -> String {
            guard let thoughtNote, !thoughtNote.isEmpty else { return base }
            return "\(base) · \(thoughtNote)"
        }
        switch PhoneMove.read(step.name, step.arguments.isEmpty ? "{}" : step.arguments, size: hands.pixels ? shown?.size ?? (1000, 1000) : (1000, 1000), allowPaste: setup.provider == .doubao) {
        case .refused(let why):
            if step.name == "type_text" {
                let tag = why.contains("valid") ? "json" : why.contains("no text") ? "empty" : why.contains("control") ? "ctrl" : "other"
                counters["type-refused-" + tag, default: 0] += 1
            }
            return outcome(false, why, detail: "参数无效(\(step.name))")
        case .ignore: over = true; ignored = true; return outcome(true, detail: "忽略杂音")
        case .reply(let text):
            if let thoughtNote { onStepNote?("核验交付 · \(thoughtNote)") }
            tell(text)
            over = true
            return outcome(true, setup.provider == .doubao ? "已传达给用户。" : "The owner got it.", detail: "核验交付", replyText: text)
        case .confirm(let question):
            onStepNote?(stepLabel("等你确认"))
            let allowed = await consent(question)
            if setup.provider == .doubao {
                return outcome(true, allowed ? "用户已同意继续。" : "用户拒绝了此操作，请立即停止并勿执行。", detail: "等待确认(\(allowed ? "同意" : "拒绝"))")
            }
            return outcome(true, allowed ? "The owner allows it." : "The owner says no. Don't do it.", detail: "confirm")
        case .hangUp(let quoted):
            if PhoneMove.farewell(quoted, heard: words), line.mayHangUp() { over = true; onHangup?(); return outcome(true, detail: "结束通话") }
            return outcome(false, setup.provider == .doubao ? "用户并未要求结束通话。" : "The owner didn't ask to end the call.", detail: "拒绝挂断")
        case .look(let seconds):
            let waitDetail = String(format: "等待加载 %.1fs", seconds)
            onStepNote?(stepLabel("等待加载"))
            patience = seconds; return outcome(true, detail: waitDetail)
        case .tap(let x, let y):
            #if DEBUG
            timings.append("tap \(step.arguments)")
            #endif
            let targetTag = (parsedArgs?["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let tapBase = String(format: "点击 %.0f,%.0f", x * 1000, y * 1000)
            let tapDetail = targetTag.isEmpty ? tapBase : "\(tapBase) [\(targetTag)]"
            onStepNote?(stepLabel(tapBase))
            if let blocked = OperationGuard.systemOverlayBlockReason(
                x: x, y: y, folds: capture?.pose?.folds == true, size: shown?.size ?? (1000, 1000)
            ) {
                counters["overlay-blocked", default: 0] += 1
                return outcome(false, blocked, detail: tapDetail)
            }
            if let why = outdated(x, y, first: first) { counters["moved", default: 0] += 1; return outcome(false, why, detail: tapDetail) }
            moved = now
            return await deliver([.tap(x, y)]) ? outcome(true, detail: tapDetail, tap: CGPoint(x: x, y: y)) : outcome(false, setup.provider == .doubao ? "点击未能送达屏幕。" : "The tap didn't arrive.", detail: tapDetail)
        case .taps(let points):
            let tapsDetail = "连点 \(points.count) 次"
            onStepNote?(stepLabel(tapsDetail))
            for (index, point) in points.enumerated() {
                if let blocked = OperationGuard.systemOverlayBlockReason(
                    x: point.x, y: point.y, folds: capture?.pose?.folds == true, size: shown?.size ?? (1000, 1000)
                ) {
                    counters["overlay-blocked", default: 0] += 1
                    return outcome(false, index == 0 ? blocked : "仅完成了前 \(index) 次点击。" + blocked, detail: tapsDetail)
                }
                if let why = outdated(point.x, point.y, first: first && index == 0) {
                    counters["moved", default: 0] += 1
                    return outcome(false, index == 0 ? why : "Only the first \(index) taps were done. " + why, detail: tapsDetail)
                }
                moved = now
                guard await deliver([.tap(point.x, point.y)]) else { return outcome(false, "Only the first \(index) taps arrived.", detail: tapsDetail) }
            }
            return outcome(true, detail: tapsDetail, tap: points.last)
        case .gestures(let gestures):
            var at = now
            let pasted = gestures.contains { if case .paste = $0 { return true }; return false }
            let actionDetail: String
            if step.name == "open_app" {
                let targetApp = (openedArg?.isEmpty == false) ? "打开 \(openedArg!)" : "打开 App"
                actionDetail = targetApp
                onStepNote?(stepLabel(targetApp))
            }
            else if pasted {
                let preview = (typedArg ?? "").prefix(18)
                actionDetail = preview.isEmpty ? "粘贴文字" : "粘贴「\(preview)」"
                onStepNote?(stepLabel("粘贴文字"))
            }
            else if step.name == "scroll" {
                let dir = (parsedArgs?["direction"] as? String ?? "").lowercased()
                let amt = (parsedArgs?["amount"] as? String ?? "").lowercased()
                let dirWord: String
                switch dir {
                case "down": dirWord = "向下"
                case "up": dirWord = "向上"
                case "left": dirWord = "向左"
                case "right": dirWord = "向右"
                default: dirWord = ""
                }
                let amtWord: String
                switch amt {
                case "fast": amtWord = "快速大滑"
                case "page": amtWord = "翻整页"
                case "little": amtWord = "微调"
                default: amtWord = "滑大半屏"
                }
                let base = dirWord.isEmpty ? "滑动屏幕" : "\(dirWord)\(amtWord)"
                if let g = gestures.first, case let .drag(x1, y1, x2, y2, _) = g {
                    actionDetail = String(format: "%@ (%.0f,%.0f→%.0f,%.0f)", base, x1 * 1000, y1 * 1000, x2 * 1000, y2 * 1000)
                } else {
                    actionDetail = base
                }
                onStepNote?(stepLabel(base))
            }
            else if step.name == "drag" {
                if let g = gestures.first, case let .drag(x1, y1, x2, y2, _) = g {
                    let dragCoords = String(format: "拖动 %.0f,%.0f→%.0f,%.0f", x1 * 1000, y1 * 1000, x2 * 1000, y2 * 1000)
                    actionDetail = dragCoords
                    onStepNote?(stepLabel(dragCoords))
                } else {
                    actionDetail = "拖动"
                    onStepNote?(stepLabel("拖动"))
                }
            }
            else if step.name == "long_press" {
                if let g = gestures.first, case let .longPress(lx, ly, lt) = g {
                    let targetTag = (parsedArgs?["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let lpBase = String(format: "长按 %.0f,%.0f (%.1fs)", lx * 1000, ly * 1000, lt)
                    actionDetail = targetTag.isEmpty ? lpBase : "\(lpBase) [\(targetTag)]"
                    onStepNote?(stepLabel(lpBase))
                } else {
                    actionDetail = "长按"
                    onStepNote?(stepLabel("长按"))
                }
            }
            else if step.name == "pinch" {
                if let g = gestures.first, case let .pinch(px, py, scale, deg, _) = g {
                    let zoomWord = scale >= 1 ? String(format: "双指放大 %.1fx", scale) : String(format: "双指缩小 %.2fx", scale)
                    let degWord = abs(deg) >= 1 ? String(format: " 旋转%.0f°", deg) : ""
                    actionDetail = String(format: "%@%@ (%.0f,%.0f)", zoomWord, degWord, px * 1000, py * 1000)
                    onStepNote?(stepLabel(zoomWord))
                } else {
                    actionDetail = "双指缩放"
                    onStepNote?(stepLabel("双指缩放"))
                }
            }
            else if step.name == "press" {
                let btn = (parsedArgs?["button"] as? String ?? "").lowercased()
                let btnLabel: String
                switch btn {
                case "home": btnLabel = "按键 回桌面(home)"
                case "back": btnLabel = "按键 返回(back)"
                case "search": btnLabel = "按键 聚焦搜索(search)"
                case "app_switcher": btnLabel = "按键 多任务(switcher)"
                case "volume_up": btnLabel = "按键 音量+(volume_up)"
                case "volume_down": btnLabel = "按键 音量-(volume_down)"
                case "return": btnLabel = "按键 回车(return)"
                case "delete": btnLabel = "按键 删除(delete)"
                default: btnLabel = "按键 \(btn)"
                }
                actionDetail = btnLabel
                onStepNote?(stepLabel(btnLabel))
            }
            else {
                actionDetail = "执行操作(\(step.name))"
                onStepNote?(stepLabel("执行操作"))
            }
            if gestures.contains(where: \.navigation) || pasted { jumped = true }
            let ok = await deliver(gestures) { at = $0 }
            moved = at
            if pasted {
                counters[ok ? "paste-ok" : "paste-fail", default: 0] += 1
            }
            if !ok {
                if setup.provider == .doubao {
                    return outcome(false, step.name == "open_app" ? "未找到该名称的 App，请尝试用搜索或换用桌面显示名。" : "手势未能送达屏幕。", detail: actionDetail)
                }
                return outcome(false, step.name == "open_app" ? "No app opened under that name. Try search." : "It didn't arrive.", detail: actionDetail)
            }
            if pasted {
                let note = setup.provider == .doubao
                    ? "已粘贴文字。请先看新画面：若弹出「允许粘贴」系统框，直接点「允许粘贴」；确认文字已出现在输入框后再点发送或按回车。"
                    : "Pasted. Look at the new screen first: if an '允许粘贴' / 'Allow Paste' dialog appeared, tap the '允许粘贴' / 'Allow Paste' button; then verify the text appeared in the field before pressing Return or tapping Send."
                return outcome(true, note, detail: actionDetail, typed: typedArg)
            }
            return outcome(true, detail: actionDetail, typed: step.name == "type_text" ? typedArg : nil, opened: step.name == "open_app" ? openedArg : nil)
        }
    }

    private func deliver(_ gestures: [Gesture], each: (Double) -> Void = { _ in }) async -> Bool {
        for gesture in gestures {
            // Nothing was sent yet, so waiting for a repair is safe.
            if !gesture.navigation {
                let limit = now + 6
                while alive, clear?() == false, now < limit, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(60)) }
            }
            each(now)
            guard gesture.valid, alive, !paused, !Task.isCancelled, let perform else {
                counters["guard-\(!gesture.valid ? "invalid" : !alive ? "dead" : paused ? "paused" : Task.isCancelled ? "cancel" : "noperf")", default: 0] += 1
                return false
            }
            guard (try? await perform(gesture)) == true else { counters["undelivered", default: 0] += 1; return false }
        }
        return true
    }

    /// A tap was chosen on one picture. If that part of the screen looks
    /// different now, the tap would land on something else.
    private func outdated(_ x: Double, _ y: Double, first: Bool) -> String? {
        guard let shown, let current = capture?.latestFrame else { return "There is no picture of the screen yet." }
        if shown.view != view { return "Another app or page came to the front. Look at the new screen." }
        guard !excused, let change = ScreenPatch.change(shown.image, current, x: x, y: y) else { excused = false; return nil }
        // A pressed key lights up for a moment, so later taps allow for more.
        guard change > (first ? 34 : 70) else { return nil }
        // Something that keeps moving can't block the same tap twice.
        excused = true
        return "The screen changed there before the tap. Look at the new screen."
    }

    private func consent(_ question: String) async -> Bool {
        let request = OwnerAsk(["text": question])
        asked = (request.id, nil)
        defer { asked = nil; onAsked?(request) }
        guard await onAsk?(request) == true else { return false }
        let end = now + 90
        while asked?.yes == nil, now < end, active, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(40)) }
        return asked?.yes == true && active
    }

    // MARK: Screen

    private func follow() async {
        guard let capture, capture.lastFrameAt != seenAt, let image = capture.latestFrame else { return }
        let at = capture.lastFrameAt, before = seen
        seenAt = at
        let next = await Task.detached(priority: .userInitiated) { ScreenPatch.outline(image) }.value
        guard !next.isEmpty else { return }
        // The screen arrives, even while nobody asks for anything.
        onFrame?()
        // iOS draws a pulsing dot while the screen is shared, so a new frame alone says nothing.
        if ScreenPatch.differs(before, next) { changedAt = at; seen = next }
    }
    private func settle(since: Double, least: Double, most: Double, rest: Double = 0.12) async {
        while active, !Task.isCancelled {
            if !pendingSteers.isEmpty { return }
            let spent = now - since
            if spent >= most * slack { return }
            // A frame from before the step says nothing about after it.
            let still = now - changedAt >= rest && seenAt > since
            // Nothing moved at all: it may only be slow to start.
            if spent >= least, still, changedAt >= since || spent >= least + 0.25 { return }
            try? await Task.sleep(for: .milliseconds(12))
        }
    }
    /// Waits for a loading page to show something new.
    private func change(within seconds: Double) async {
        let start = now
        while active, !Task.isCancelled, now - start < seconds {
            if !pendingSteers.isEmpty { return }
            if changedAt > start { await settle(since: changedAt, least: 0.15, most: 1); return }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }
    /// `step` is when the last step was sent, if the picture is to show its result.
    private func picture(
        after step: Double? = nil,
        turn: Int = 0,
        maxSteps: Int = 28,
        goal: String = "",
        criteria: String = "",
        warnings: [String] = [],
        missedTap: CGPoint? = nil,
        chinese: Bool = false
    ) async -> [String: Any]? {
        guard let capture, let image = capture.latestFrame, ScreenFrame.hasContrast(image) else { return nil }
        let view = view, side = setup.tuning.side ?? 1024
        guard let photo = await Task.detached(priority: .userInitiated, operation: {
            ScreenPatch.photo(image, tall: side, mark: missedTap)
        }).value else { return nil }
        shown = (image, view, (Double(photo.width), Double(photo.height)))
        counters["pictures", default: 0] += 1
        let unchanged = step.map { changedAt < $0 } == true
        let caption: String
        if chinese {
            var lines = [String]()
            let trimmedGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
            let goalShort = trimmedGoal.count > 42 ? String(trimmedGoal.prefix(41)) + "…" : trimmedGoal
            let goalSuffix = goalShort.isEmpty ? "" : " · 目标：\(goalShort)"
            lines.append("【当前状态】第 \(turn + 1)/\(maxSteps) 步 · \(Self.runtimeClock())\(goalSuffix)")
            let trimmedCriteria = criteria.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedCriteria.isEmpty {
                lines.append("【验收条件】\(trimmedCriteria)")
            }
            if let missedTap {
                let mx = Int((missedTap.x * 1000).rounded())
                let my = Int((missedTap.y * 1000).rounded())
                lines.append("【点偏标注】图中红圈是你上一步点击但画面无变化的位置 (\(mx), \(my))，请据此微调坐标或更换操作方式。")
            } else if unchanged {
                lines.append("【画面反馈】上一步操作后画面没有变化，可能仍在加载、点偏或已滑到底。")
            }
            if !warnings.isEmpty {
                lines.append("【纠偏提醒】" + warnings.joined(separator: "\n"))
            }
            lines.append(hands.pixels ? "当前屏幕（\(photo.width)×\(photo.height) 像素）：" : "当前屏幕：")
            caption = lines.joined(separator: "\n")
        } else {
            var parts = [hands.pixels ? "The screen now, \(photo.width) by \(photo.height) pixels" : "The screen now"]
            if unchanged { parts.append(". Nothing on it changed since your last step, so it may still be loading") }
            if let missedTap {
                parts.append(". The red crosshair marks your last tap at (\(Int((missedTap.x * 1000).rounded())), \(Int((missedTap.y * 1000).rounded()))) which had no effect")
            }
            var text = parts.joined() + ":"
            if !warnings.isEmpty { text = warnings.joined(separator: "\n") + "\n" + text }
            caption = text
        }
        return ["role": "user", "content": [
            ["type": "text", "text": caption],
            ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + photo.data.base64EncodedString()]],
        ] as [[String: Any]]]
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm E"
        return f
    }()
    private static func runtimeClock() -> String { clockFormatter.string(from: Date()) }

    // MARK: Model

    private struct Piece { struct Call { let index: Int; let id: String?; let name: String?; let arguments: String? }; var text: String?; var calls = [Call]() }

    private(set) var spent = 0.0

    /// The screen changed after the picture, before the first step was chosen.
    private struct Moved: Error {}

    /// With `watch`, a screen that moves on ends this with `Moved`, so a new
    /// picture can go out at once instead of an answer to an old one.
    private func ask(_ messages: [[String: Any]], watch: Bool, boostThinking: Bool = false, allowTools: Bool = true) throws -> AsyncThrowingStream<Piece, Error> {
        var request = URLRequest(url: setup.provider.chatURL, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if setup.provider == .openRouter { request.setValue("Mobile Dive", forHTTPHeaderField: "X-Title") }
        request.networkServiceType = .responsiveData
        request.httpBody = try JSONSerialization.data(
            withJSONObject: setup.body(messages, hands: hands, folds: capture?.pose?.folds == true, boostThinking: boostThinking, allowTools: allowTools)
        )
        let provider = setup.provider
        let looked = seen, started = now, sent = request
        return AsyncThrowingStream { feed in
            var chosen = false
            let reader = Task { @MainActor [weak self] in
                do {
                    guard let (bytes, response) = try await self?.first(sent) else { feed.finish(); return }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        #if DEBUG
                        var reply = Data()
                        for try await byte in bytes { reply.append(byte); if reply.count > 600 { break } }
                        self?.timings.append("HTTP \(status) " + String(decoding: reply, as: UTF8.self))
                        #endif
                        throw Refusal(status: status, provider: provider)
                    }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data: "), line != "data: [DONE]",
                              let event = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8))) as? [String: Any] else { continue }
                        if let error = event["error"] as? [String: Any] { throw Refusal(status: error["code"] as? Int ?? 500, provider: provider) }
                        if let cost = (event["usage"] as? [String: Any])?["cost"] as? Double { self?.spent += cost }
                        let delta = ((event["choices"] as? [[String: Any]])?.first?["delta"]) as? [String: Any]
                        var piece = Piece(text: delta?["content"] as? String)
                        piece.calls = (delta?["tool_calls"] as? [[String: Any]] ?? []).map {
                            let function = $0["function"] as? [String: Any]
                            return .init(index: $0["index"] as? Int ?? 0, id: $0["id"] as? String, name: function?["name"] as? String, arguments: function?["arguments"] as? String)
                        }
                        if !piece.calls.isEmpty || piece.text?.isEmpty == false { chosen = true }
                        feed.yield(piece)
                    }
                    feed.finish()
                } catch { feed.finish(throwing: error) }
            }
            let guardian = Task { @MainActor [weak self] in
                while watch, !chosen, !Task.isCancelled, let self {
                    if changedAt > started - 0.05, now - changedAt >= 0.14, ScreenPatch.majorChange(looked, seen) { feed.finish(throwing: Moved()); return }
                    try? await Task.sleep(for: .milliseconds(35))
                }
            }
            feed.onTermination = { _ in reader.cancel(); guardian.cancel() }
        }
    }
    /// Now and then a request sits in a queue for eight seconds. A second one
    /// is sent after a while, and whichever answers first counts.
    private func first(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        let http = http
        #if DEBUG
        let meter = Meter { [weak self] note in Task { @MainActor in self?.timings.append(note) } }
        #else
        let meter: Meter? = nil
        #endif
        return try await withThrowingTaskGroup(of: (URLSession.AsyncBytes, URLResponse).self) { group in
            group.addTask { try await http.bytes(for: request, delegate: meter) }
            group.addTask {
                try await Task.sleep(for: .seconds(2.2))
                return try await http.bytes(for: request, delegate: meter)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    struct Refusal: Error {
        let status: Int
        var provider: RouterSetup.Provider = .openRouter
        var fault: FlightFault {
            if provider == .doubao {
                switch status {
                case 400: return .service("火山方舟拒绝了当前模型参数，请检查高级设置。", by: "火山方舟")
                case 401: return .account("火山方舟 API Key 无效，请在设置中重新填写。", at: "火山引擎")
                case 404: return .service("该豆包模型尚未在方舟控制台开通（ModelNotOpen）。", by: "火山方舟")
                case 402, 429: return .service("火山方舟额度不足或触发限流，请稍后再试。", by: "火山方舟")
                case 403: return .service("当前火山方舟 API Key 无权访问该模型。", by: "火山方舟")
                default: return FlightFault.service("火山方舟请求失败。", by: "火山方舟").traced("HTTP \(status)")
                }
            }
            switch status {
            case 400: return .service("The model turned down its settings. Look under Your AI, Advanced.", by: "OpenRouter")
            case 401: return .account("OpenRouter didn’t accept the saved key. Connect it again.", at: "OpenRouter")
            case 404: return .service("No service on OpenRouter runs this model with these settings.", by: "OpenRouter")
            case 402: return .service("Your OpenRouter credit has run out.", by: "OpenRouter")
            case 403: return .service("This OpenRouter key isn’t allowed to use the model.", by: "OpenRouter")
            default: return FlightFault.service("OpenRouter couldn’t do that step.", by: "OpenRouter").traced("HTTP \(status)")
            }
        }
    }
    /// Opens the connection before the first request needs it.
    private func warm() {
        guard setup.provider == .openRouter else { return }
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/key")!, timeoutInterval: 8)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let http = http
        Task.detached { _ = try? await http.data(for: request) }
    }
}
/// Where a request's time goes, in development builds: connecting, sending the
/// picture, or waiting for the model.
final class Meter: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let note: (String) -> Void
    init(_ note: @escaping (String) -> Void) { self.note = note }
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let last = metrics.transactionMetrics.last, let start = last.fetchStartDate else { return }
        func at(_ date: Date?) -> String { date.map { String(format: "%.2f", $0.timeIntervalSince(start)) } ?? "–" }
        note("net \(last.networkProtocolName ?? "?") \(last.isReusedConnection ? "reused" : "new") begun \(at(last.requestStartDate)) sent \(at(last.requestEndDate)) answer \(at(last.responseStartDate)) \(last.countOfRequestBodyBytesSent / 1000) KB")
    }
}

/// Holds back the first step until its owner has really finished talking.
@MainActor final class Gate {
    private var state: Bool?
    private var waiting = [CheckedContinuation<Bool, Never>]()
    init(open: Bool) { state = open ? true : nil }
    func pass() { end(true) }
    func shut() { end(false) }
    private func end(_ value: Bool) {
        guard state == nil else { return }
        state = value
        waiting.forEach { $0.resume(returning: value) }
        waiting.removeAll()
    }
    func wait() async -> Bool {
        if let state { return state }
        return await withCheckedContinuation { waiting.append($0) }
    }
}

struct EarsWords: Sendable { let text: String; let final: Bool; let finished: Double }

protocol StreamingEars: AnyObject, Sendable {
    var mayRetry: Bool { get }
    func open() async throws
    func send(_ sound: Data)
    func next() async throws -> EarsWords?
    func close()
}

/// Streaming speech recognition via OpenRouter (ElevenLabs Scribe).
final class RouterEars: StreamingEars, @unchecked Sendable {
    typealias Words = EarsWords
    private static let settings = "&audio_format=pcm_16000&commit_strategy=vad&vad_silence_threshold_secs=0.45&min_silence_duration_ms=100&filter_background_audio=true"
    private let socket: URLSessionWebSocketTask
    private let session = URLSession(configuration: .ephemeral)
    private(set) var mayRetry = true

    init(key: String, model: RouterSetup.Ears) {
        var request = URLRequest(url: URL(string: "wss://openrouter.ai/api/alpha/realtime?model=" + model.rawValue + Self.settings)!, timeoutInterval: 20)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("Mobile Dive", forHTTPHeaderField: "X-Title")
        socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 1 << 20
    }
    func open() async throws {
        socket.resume()
        while true {
            let event = try await receive()
            if event["message_type"] as? String == "session_started" { return }
            if (event["message_type"] as? String ?? "").contains("error") { throw FlightFault.service("OpenRouter turned down speech recognition.", by: "OpenRouter") }
        }
    }
    func send(_ sound: Data) {
        socket.send(.string("{\"message_type\":\"input_audio_chunk\",\"commit\":false,\"sample_rate\":16000,\"audio_base_64\":\"" + sound.base64EncodedString() + "\"}")) { _ in }
    }
    /// Nil when the line was closed on purpose.
    func next() async throws -> EarsWords? {
        while true {
            let event = try await receive()
            let text = event["text"] as? String ?? ""
            switch event["message_type"] as? String {
            case "partial_transcript": return EarsWords(text: text, final: false, finished: event["turn_probability"] as? Double ?? 0)
            case "committed_transcript", "committed_transcript_with_timestamps": return EarsWords(text: text, final: true, finished: 1)
            case "session_time_limit_exceeded": throw URLError(.networkConnectionLost)
            default: continue
            }
        }
    }
    private func receive() async throws -> [String: Any] {
        do {
            while true {
                try Task.checkCancellation()
                let data: Data
                switch try await socket.receive() {
                case .string(let text): data = Data(text.utf8)
                case .data(let bytes): data = bytes
                @unknown default: continue
                }
                if let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { return event }
            }
        } catch {
            if error is CancellationError { throw error }
            switch (socket.response as? HTTPURLResponse)?.statusCode {
            case 401: mayRetry = false; throw GlideError.account("OpenRouter didn’t accept the saved key. Connect it again.")
            case 402: mayRetry = false; throw FlightFault.service("Your OpenRouter credit is too low. A call needs about $1 to start.", by: "OpenRouter")
            case 403: mayRetry = false; throw FlightFault.service("This OpenRouter key isn’t allowed to use live speech.", by: "OpenRouter")
            case 429: throw FlightFault.service("OpenRouter is busy. Wait a minute and try again.", by: "OpenRouter")
            default: throw error
            }
        }
    }
    func close() {
        socket.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}

/// 豆包流式语音识别 2.0（火山引擎 OpenSpeech v3 二进制协议，X-Api-Key 鉴权）。
final class DoubaoEars: StreamingEars, @unchecked Sendable {
    private let socket: URLSessionWebSocketTask
    private let session = URLSession(configuration: .ephemeral)
    private let lock = NSLock()
    private let requestID = UUID().uuidString
    private var sequence: Int32 = 1
    private var started = false
    private var closed = false
    private var pendingAudio = [Data]()
    private var pendingBytes = 0
    private var queued = [EarsWords]()
    private var tracker = DoubaoUtteranceTracker()
    private(set) var mayRetry = true

    init(config: DoubaoConfig) {
        var request = URLRequest(url: DoubaoASRProtocol.defaultEndpoint, timeoutInterval: 20)
        request.setValue(config.speechKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue(config.asrResourceID.isEmpty ? DoubaoASRProtocol.defaultResourceID : config.asrResourceID,
                         forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(requestID, forHTTPHeaderField: "X-Api-Request-Id")
        socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 1 << 20
    }

    func open() async throws {
        socket.resume()
        let startFrame = try DoubaoASRProtocol.makeStartFrame(
            requestID: requestID,
            sequence: 1,
            hotwords: VoiceTriggerChoice.hotwords()
        )
        do {
            try await socket.send(.data(startFrame))
        } catch {
            throw classify(error)
        }
        let buffered = lock.withLock { () -> [Data] in
            started = true
            let out = pendingAudio
            pendingAudio.removeAll()
            pendingBytes = 0
            return out
        }
        for chunk in buffered { send(chunk) }
    }

    func send(_ sound: Data) {
        guard !sound.isEmpty else { return }
        let frame: Data? = lock.withLock {
            guard !closed else { return nil }
            guard started else {
                // 最多缓存建连前 5 秒音频（16kHz 16-bit mono = 32KB/s）。
                guard pendingBytes + sound.count <= 160_000 else { return nil }
                pendingAudio.append(sound)
                pendingBytes += sound.count
                return nil
            }
            sequence += 1
            return try? DoubaoASRProtocol.makeAudioFrame(audio: sound, sequence: sequence, isFinal: false)
        }
        guard let frame else { return }
        socket.send(.data(frame)) { _ in }
    }

    func next() async throws -> EarsWords? {
        while true {
            if let buffered = lock.withLock({ queued.isEmpty ? nil : queued.removeFirst() }) {
                return buffered
            }
            let data: Data
            do {
                try Task.checkCancellation()
                switch try await socket.receive() {
                case .data(let bytes): data = bytes
                case .string(let text): data = Data(text.utf8)
                @unknown default: continue
                }
            } catch {
                if error is CancellationError { throw error }
                if lock.withLock({ closed }) { return nil }
                throw classify(error)
            }
            guard let transcript = try DoubaoASRProtocol.parseServerFrame(data) else { continue }
            let events = lock.withLock { tracker.ingest(transcript) }
            if !events.isEmpty {
                lock.withLock {
                    queued.append(contentsOf: events.map { EarsWords(text: $0.text, final: $0.isFinal, finished: $0.isFinal ? 1 : 0) })
                }
            }
            if transcript.isLastPackage {
                if let buffered = lock.withLock({ queued.isEmpty ? nil : queued.removeFirst() }) {
                    return buffered
                }
                return nil
            }
        }
    }

    private func classify(_ error: Error) -> Error {
        if let protocolError = error as? DoubaoProtocolError {
            return FlightFault.service(protocolError.localizedDescription, by: "豆包语音")
        }
        switch (socket.response as? HTTPURLResponse)?.statusCode {
        case 401: mayRetry = false; return GlideError.account("豆包语音 API Key 无效，请在设置中重新填写。")
        case 402: mayRetry = false; return FlightFault.service("豆包语音额度不足，请先充值或检查资源包。", by: "豆包语音")
        case 403: mayRetry = false; return FlightFault.service("当前豆包语音 API Key 无权使用流式语音识别 2.0。", by: "豆包语音")
        case 429: return FlightFault.service("豆包语音服务繁忙，请稍后再试。", by: "豆包语音")
        default: return error
        }
    }

    func close() {
        let shouldFinish = lock.withLock { () -> Int32? in
            guard !closed else { return nil }
            closed = true
            pendingAudio.removeAll()
            pendingBytes = 0
            guard started else { return nil }
            sequence += 1
            return sequence
        }
        if let seq = shouldFinish, let finalFrame = try? DoubaoASRProtocol.makeAudioFrame(audio: Data(), sequence: seq, isFinal: true) {
            socket.send(.data(finalFrame)) { _ in }
        }
        socket.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}
