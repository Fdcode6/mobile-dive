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
    }
    func setPaused(_ value: Bool) {
        guard value != paused else { return }
        paused = value
        if paused {
            microphone.enabled = false
            microphone.send = nil
            work?.cancel(); work = nil
            early?.gate.shut(); early = nil
            ahead?.done.cancel(); ahead = nil
            quick = ""
            let current = ears
            ears = nil
            current?.close()
        } else {
            workedAt = now
            wakePauseWaiters()
            if alive, ears != nil { microphone.enabled = true }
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
        if echoes(words) {
            if heard.final { counters["echo", default: 0] += 1; early?.gate.shut(); early = nil }
            return
        }
        onHeard?(words, heard.final)
        if heard.final {
            defer { ahead = nil }
            counters["heard", default: 0] += 1
            #if DEBUG
            timings.append("words \(words)")
            #endif
            quietAt = microphone.lastLoud
            timings.append(String(format: "heard %.2fs after the voice stopped%@", now - quietAt, early?.words == words ? ", already thinking" : ""))
            if !quick.isEmpty, quick == Self.plain(words) {
                quick = ""
            } else if let early, Self.plain(early.words) == Self.plain(words) {
                self.early = nil
                line.moved()
                early.gate.pass()
            } else {
                quick = ""
                early?.gate.shut(); early = nil
                if !instantly(words) { begin(words, gate: Gate(open: true)) }
            }
        } else if work == nil || early != nil, Self.plain(early?.words ?? "") != Self.plain(words) {
            // Still talking: what was started for half a sentence is dropped.
            if let early { early.gate.shut(); self.early = nil; work?.cancel(); work = nil }
            if ahead == nil, work == nil, setup.eager, let app = PhoneMove.opening(words) { open(ahead: app) }
            guard setup.eager, heard.finished >= 0.55, quick != Self.plain(words) else { return }
            quietAt = microphone.lastLoud
            if instantly(words) { quick = Self.plain(words); return }
            let gate = Gate(open: false)
            early = (words, gate)
            begin(words, gate: gate, keep: true)
        }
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
            onStepNote?("快捷执行中…")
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
    /// "Open Maps" or "go home" needs no model. Only a whole sentence counts.
    private func instantly(_ words: String) -> Bool {
        guard setup.instant, let gesture = PhoneMove.instant(words) else { return false }
        counters["instant", default: 0] += 1
        let started = now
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
                history.append(["role": "user", "content": "The owner says: " + words + "\n(Mobile Dive already did that by itself.)"])
                history.append(["role": "assistant", "content": "OK."])
                onStep?(.success)
            } else if !Task.isCancelled { await serve(words, gate: Gate(open: true)) }
            if !Task.isCancelled { workedAt = now; work = nil }
        }
        return true
    }
    private var quick = ""

    // MARK: Working

    private struct Step { var id = ""; var name = ""; var arguments = ""; var done = false }
    private struct Outcome { let step: Step; let ok: Bool; let note: String }

    private func serve(_ words: String, gate: Gate) async {
        if quietAt == 0 { quietAt = now }
        var opened = ""
        if let ahead, await ahead.done.value { opened = "\n(You already opened \(ahead.app) while they were talking.)" }
        let request: [String: Any] = ["role": "user", "content": "The owner says: " + words + opened]
        var before = 0.0
        var kept = false, finished = false
        defer {
            // A request the owner talked over is closed, so it isn't taken up again.
            if kept, !finished { history.append(["role": "assistant", "content": "I stopped there, because the owner said something new."]) }
        }
        func keep() { if !kept { kept = true; history.append(request) } }
        var talked = false
        var actedAt: Double?, restarts = 0
        for turn in 0..<50 {
            guard active, !Task.isCancelled else { return }
            // After one start-over the screen has to rest, or a long animation
            // would cost a request for every frame.
            if turn > 0 || now - changedAt < 0.13 { await settle(since: changedAt - 0.001, least: 0, most: restarts > 0 ? 1.2 : 0.35, rest: restarts > 0 ? 0.20 : 0.10) }
            guard let picture = await picture(after: actedAt) else { try? await Task.sleep(for: .milliseconds(100)); continue }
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
                    outcomes.append(Outcome(step: step, ok: false, note: "Not done yet. Look at the new screen first."))
                    return true
                }
                let result = await carryOut(step, words: words, first: index == 0, moved: &moved, jumped: &jumped, patience: &patience, over: &over)
                guard !Task.isCancelled else { return false }
                outcomes.append(result)
                return true
            }
            do {
                onStepNote?(restarts > 0 ? "画面变动，重看…" : "第 \(turn + 1) 步思考中…")
                for try await piece in try ask(history + (kept ? [] : [request]) + [picture], watch: restarts == 0) {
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
                if let refusal, [401, 402, 403].contains(refusal.status) || strikes > 8 { mayRejoin = false; onError?(refusal.fault); return }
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
                // Plain words are an answer too.
                history.append(["role": "assistant", "content": said.isEmpty ? "Done." : said])
                if !said.isEmpty, !talked { tell(said) }
                finished = true
                return
            }
            history.append(["role": "assistant", "content": said, "tool_calls": steps.map {
                ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments.isEmpty ? "{}" : $0.arguments]] as [String: Any]
            }])
            for outcome in outcomes {
                if outcome.step.name == "reply" { talked = true }
                history.append(["role": "tool", "tool_call_id": outcome.step.id, "content": (outcome.ok ? "ok. " : "failed. ") + outcome.note])
            }
            if history.count > 160 { trim() }
            // An answer ends the request. A word on the way, sent with other steps, doesn't.
            if over, moved == 0 { finished = true; return }
            if moved > 0 {
                onStep?(outcomes.allSatisfy(\.ok) ? .success : .failed)
                // The model needs about a second, and a screen that is still moving
                // starts it over. So ask early rather than wait for certainty.
                await settle(since: moved, least: jumped ? 0.3 : 0.12, most: jumped ? 2.2 : 1.2)
            }
            if patience > 0 { await change(within: patience) }
            actedAt = moved > 0 ? moved : nil
        }
        finished = true
        tell("That took too many steps, so I stopped.")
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
        onAnswer?(String(words.prefix(2048)))
    }

    private func carryOut(_ step: Step, words: String, first: Bool, moved: inout Double, jumped: inout Bool, patience: inout Double, over: inout Bool) async -> Outcome {
        let known = ["tap", "scroll", "type_text", "open_app", "press", "drag", "wait", "reply", "confirm", "hang_up", "ignore"].contains(step.name)
        counters[known ? step.name : "other", default: 0] += 1
        func outcome(_ ok: Bool, _ note: String = "") -> Outcome { Outcome(step: step, ok: ok, note: note) }
        switch PhoneMove.read(step.name, step.arguments.isEmpty ? "{}" : step.arguments, size: hands.pixels ? shown?.size ?? (1000, 1000) : (1000, 1000), allowPaste: setup.provider == .doubao) {
        case .refused(let why):
            if step.name == "type_text" {
                let tag = why.contains("valid") ? "json" : why.contains("no text") ? "empty" : why.contains("control") ? "ctrl" : "other"
                counters["type-refused-" + tag, default: 0] += 1
            }
            return outcome(false, why)
        case .ignore: over = true; ignored = true; return outcome(true)
        case .reply(let text):
            tell(text)
            over = true
            return outcome(true, "The owner got it.")
        case .confirm(let question):
            onStepNote?("等你确认…")
            return outcome(true, await consent(question) ? "The owner allows it." : "The owner says no. Don't do it.")
        case .hangUp(let quoted):
            if PhoneMove.farewell(quoted, heard: words), line.mayHangUp() { over = true; onHangup?(); return outcome(true) }
            return outcome(false, "The owner didn't ask to end the call.")
        case .look(let seconds):
            onStepNote?("等待页面加载…")
            patience = seconds; return outcome(true)
        case .tap(let x, let y):
            #if DEBUG
            timings.append("tap \(step.arguments)")
            #endif
            onStepNote?(String(format: "点击 %.0f,%.0f", x * 1000, y * 1000))
            if let why = outdated(x, y, first: first) { counters["moved", default: 0] += 1; return outcome(false, why) }
            moved = now
            return await deliver([.tap(x, y)]) ? outcome(true) : outcome(false, "The tap didn't arrive.")
        case .taps(let points):
            onStepNote?("连点 \(points.count) 次…")
            for (index, point) in points.enumerated() {
                if let why = outdated(point.x, point.y, first: first && index == 0) {
                    counters["moved", default: 0] += 1
                    return outcome(false, index == 0 ? why : "Only the first \(index) taps were done. " + why)
                }
                moved = now
                guard await deliver([.tap(point.x, point.y)]) else { return outcome(false, "Only the first \(index) taps arrived.") }
            }
            return outcome(true)
        case .gestures(let gestures):
            var at = now
            let pasted = gestures.contains { if case .paste = $0 { return true }; return false }
            if step.name == "open_app" { onStepNote?("打开 App…") }
            else if pasted { onStepNote?("粘贴文字…") }
            else if step.name == "scroll" { onStepNote?("滑动屏幕…") }
            else if step.name == "drag" { onStepNote?("拖动中…") }
            else { onStepNote?("执行操作…") }
            if gestures.contains(where: \.navigation) || pasted { jumped = true }
            let ok = await deliver(gestures) { at = $0 }
            moved = at
            if pasted {
                counters[ok ? "paste-ok" : "paste-fail", default: 0] += 1
            }
            if !ok {
                return outcome(false, step.name == "open_app" ? "No app opened under that name. Try search." : "It didn't arrive.")
            }
            if pasted {
                return outcome(true, "Pasted. Look at the new screen first: if an '允许粘贴' / 'Allow Paste' dialog appeared, tap the '允许粘贴' / 'Allow Paste' button; then verify the text appeared in the field before pressing Return or tapping Send.")
            }
            return outcome(true)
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
            if changedAt > start { await settle(since: changedAt, least: 0.15, most: 1); return }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }
    /// `step` is when the last step was sent, if the picture is to show its result.
    private func picture(after step: Double? = nil) async -> [String: Any]? {
        guard let capture, let image = capture.latestFrame, ScreenFrame.hasContrast(image) else { return nil }
        let view = view, side = setup.tuning.side ?? 1024
        guard let photo = await Task.detached(priority: .userInitiated, operation: { ScreenPatch.photo(image, tall: side) }).value else { return nil }
        shown = (image, view, (Double(photo.width), Double(photo.height)))
        counters["pictures", default: 0] += 1
        return ["role": "user", "content": [
            ["type": "text", "text": (hands.pixels ? "The screen now, \(photo.width) by \(photo.height) pixels" : "The screen now")
                + (step.map { changedAt < $0 } == true ? ". Nothing on it changed since your last step, so it may still be loading:" : ":")],
            ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + photo.data.base64EncodedString()]],
        ] as [[String: Any]]]
    }

    // MARK: Model

    private struct Piece { struct Call { let index: Int; let id: String?; let name: String?; let arguments: String? }; var text: String?; var calls = [Call]() }

    private(set) var spent = 0.0

    /// The screen changed after the picture, before the first step was chosen.
    private struct Moved: Error {}

    /// With `watch`, a screen that moves on ends this with `Moved`, so a new
    /// picture can go out at once instead of an answer to an old one.
    private func ask(_ messages: [[String: Any]], watch: Bool) throws -> AsyncThrowingStream<Piece, Error> {
        var request = URLRequest(url: setup.provider.chatURL, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if setup.provider == .openRouter { request.setValue("Mobile Dive", forHTTPHeaderField: "X-Title") }
        request.networkServiceType = .responsiveData
        request.httpBody = try JSONSerialization.data(withJSONObject: setup.body(messages, hands: hands, folds: capture?.pose?.folds == true))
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
        let startFrame = try DoubaoASRProtocol.makeStartFrame(requestID: requestID, sequence: 1)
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
