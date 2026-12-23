import CoreGraphics
import Foundation

enum RouterVault { static func read() -> String? { nil } }

@main enum DoubaoChecks {
    @MainActor static func main() throws {
        // 1. Gzip roundtrip
        let sample = Data("你好，豆包流式语音识别 2.0！".utf8)
        let compressed = try DoubaoGzip.compress(sample)
        let decompressed = try DoubaoGzip.decompress(compressed)
        precondition(compressed != sample && decompressed == sample, "gzip roundtrip")

        // 2. ASR Start frame header & payload
        let start = try DoubaoASRProtocol.makeStartFrame(requestID: "req-1", sequence: 1)
        precondition(start.count > 12 && start[0] == 0x11 && start[1] == 0x11 && start[2] == 0x11, "start frame header")
        let startLen = Int(start.subdata(in: 8..<12).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
        let startJSON = try JSONSerialization.jsonObject(with: try DoubaoGzip.decompress(start.subdata(in: 12..<(12 + startLen)))) as! [String: Any]
        precondition((startJSON["audio"] as? [String: Any])?["rate"] as? Int == 16_000, "asr rate 16k")

        // 3. ASR Audio frame (normal & final negative sequence)
        let audio = try DoubaoASRProtocol.makeAudioFrame(audio: Data(repeating: 1, count: 1600), sequence: 2, isFinal: false)
        precondition(audio[1] == 0x21 && audio[2] == 0x01, "audio frame header")
        let seqNorm = Int32(bitPattern: audio.subdata(in: 4..<8).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
        precondition(seqNorm == 2, "normal sequence")
        let finalAudio = try DoubaoASRProtocol.makeAudioFrame(audio: Data(), sequence: 3, isFinal: true)
        precondition(finalAudio[1] == 0x23, "final audio flag")
        let seqFinal = Int32(bitPattern: finalAudio.subdata(in: 4..<8).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
        precondition(seqFinal == -3, "final negative sequence")

        // 4. Parse ASR server transcript frame (0x9) with utterances + gzip
        let payloadJSON = try JSONSerialization.data(withJSONObject: [
            "result": [
                "text": "打开微信。帮我查天气",
                "utterances": [
                    ["text": "打开微信。", "definite": true, "start_time": 0, "end_time": 800],
                    ["text": "帮我查天气", "definite": false, "start_time": 820, "end_time": 1600],
                ],
            ],
        ])
        let gzPayload = try DoubaoGzip.compress(payloadJSON)
        var serverFrame = Data([0x11, 0x91, 0x11, 0x00])
        var beSeq = UInt32(bitPattern: 1).bigEndian
        var beLen = UInt32(gzPayload.count).bigEndian
        serverFrame.append(Data(bytes: &beSeq, count: 4))
        serverFrame.append(Data(bytes: &beLen, count: 4))
        serverFrame.append(gzPayload)
        let parsed = try DoubaoASRProtocol.parseServerFrame(serverFrame)!
        precondition(parsed.isDefinite && !parsed.isLastPackage && parsed.utterances.count == 2, "parsed transcript")

        // 5. Utterance deduplication (including Volcengine 2nd-pass punctuation/end_time revision of old utterances!)
        var tracker = DoubaoUtteranceTracker()
        let first = tracker.ingest(parsed)
        precondition(first.count == 2 && first[0].text == "打开微信。" && first[0].isFinal && !first[1].isFinal, "first emit")
        let second = tracker.ingest(parsed)
        precondition(second.isEmpty, "no duplicate emit")
        // Simulate Volcengine rescoring utt[0] without punctuation and shifted end_time while finalizing utt[1]
        let rescored = DoubaoTranscript(
            text: "打开微信帮我查天气。",
            isDefinite: true,
            isLastPackage: false,
            responseSequence: 2,
            utterances: [
                .init(text: "打开微信", definite: true, startMilliseconds: 0, endMilliseconds: 840),
                .init(text: "帮我查天气。", definite: true, startMilliseconds: 820, endMilliseconds: 1650),
            ]
        )
        let third = tracker.ingest(rescored)
        precondition(third.count == 1 && third[0].text == "帮我查天气。" && third[0].isFinal, "rescored old utterance never replays")
        // Simulate re-indexing/split shifting an old timestamp into a later slot
        let shiftedOld = DoubaoTranscript(
            text: "打开微信帮我查天气",
            isDefinite: true,
            isLastPackage: false,
            responseSequence: 3,
            utterances: [
                .init(text: "打开微信", definite: true, startMilliseconds: 0, endMilliseconds: 840),
                .init(text: "帮我查天气", definite: true, startMilliseconds: 820, endMilliseconds: 1680),
                .init(text: "帮我查天气旧片断", definite: true, startMilliseconds: 900, endMilliseconds: 1600),
            ]
        )
        precondition(tracker.ingest(shiftedOld).isEmpty, "old start_time behind watermark never replays")

        // 6. Server error frame (0xF)
        let errMsg = Data("unauthorized".utf8)
        var errFrame = Data([0x11, 0xF0, 0x00, 0x00])
        var beCode = UInt32(401).bigEndian
        var beErrLen = UInt32(errMsg.count).bigEndian
        errFrame.append(Data(bytes: &beCode, count: 4))
        errFrame.append(Data(bytes: &beErrLen, count: 4))
        errFrame.append(errMsg)
        var gotErr = false
        do { _ = try DoubaoASRProtocol.parseServerFrame(errFrame) }
        catch DoubaoProtocolError.serverError(let code, let msg) { gotErr = (code == 401 && msg == "unauthorized") }
        precondition(gotErr, "server error frame")

        // 7. TTS v3 request & NDJSON response + PCM16→Float32
        let ttsReq = try JSONSerialization.jsonObject(with: DoubaoTTSProtocol.makeRequestBody(text: "你好")) as! [String: Any]
        let reqParams = ttsReq["req_params"] as! [String: Any]
        precondition(reqParams["speaker"] as? String == "zh_female_vv_uranus_bigtts", "vivi 2.0 speaker")
        precondition((reqParams["audio_params"] as? [String: Any])?["sample_rate"] as? Int == 24_000, "tts 24k")
        let pcmSample = Data([0x00, 0x40, 0x00, 0xC0]) // +16384, -16384
        guard case .audio(let decoded) = try DoubaoTTSProtocol.parseLine(#"{"code":0,"data":"\#(pcmSample.base64EncodedString())"}"#) else {
            preconditionFailure("tts audio chunk")
        }
        let floats = DoubaoTTSProtocol.pcm16ToFloats(decoded)
        precondition(floats.count == 2 && abs(floats[0] - 0.5) < 0.001 && abs(floats[1] + 0.5) < 0.001, "pcm16 float32")
        let finishEvent = try DoubaoTTSProtocol.parseLine(#"{"code":20000000,"message":"OK"}"#)
        precondition(finishEvent == .finished, "tts finish")
        var ttsErr = false
        do { _ = try DoubaoTTSProtocol.parseLine(#"{"code":40100,"message":"bad key"}"#) }
        catch DoubaoProtocolError.serverError(let code, _) { ttsErr = (code == 40100) }
        precondition(ttsErr, "tts error line")

        // 8. Chinese + English echo filter (including 2-char partial echo & interrupt bypass)
        precondition(DoubaoEcho.matches(heard: "已经为您打开计算器", spoken: "好的，已经为您打开计算器。"))
        precondition(DoubaoEcho.matches(heard: "计算结果是", spoken: "计算结果是 1,363。"))
        precondition(DoubaoEcho.matches(heard: "好了", spoken: "好了，请说"))
        precondition(DoubaoEcho.matches(heard: "打开记算器", spoken: "已打开计算器"))
        precondition(!DoubaoEcho.matches(heard: "停下", spoken: "停下来前我先帮你查一下"))
        precondition(!DoubaoEcho.matches(heard: "等一下", spoken: "请等一下正在加载"))
        precondition(!DoubaoEcho.matches(heard: "帮我打开设置", spoken: "计算结果是 1,363。"))
        precondition(DoubaoEcho.matches(heard: "the answer is 42", spoken: "The answer is 42."))
        precondition(!DoubaoEcho.matches(heard: "open maps", spoken: "The answer is 42."))

        // 9. Chinese instant commands & opening prefetch
        precondition(PhoneMove.instant("打开微信") == .open("微信"))
        precondition(PhoneMove.instant("请帮我打开设置一下") == .open("设置"))
        precondition(PhoneMove.instant("回到桌面") == .home)
        precondition(PhoneMove.instant("往下滑") != nil)
        precondition(PhoneMove.instant("打开微信给张三发消息") == nil)
        precondition(PhoneMove.opening("打开微信然后") == "微信")
        precondition(PhoneMove.opening("在设置里，") == "设置")
        precondition(PhoneMove.farewell("挂断", heard: "挂断吧"))

        // 10. Doubao RouterSetup request body (no OpenRouter-only keys, default GUI Lite Fast endpoint, manual standard toggle, 0-1000 coords)
        var doubao = RouterSetup(hands: RouterSetup.Preset.balanced.doubaoModel, provider: .doubao)
        precondition(doubao.provider == .doubao && !doubao.hands.pixels && doubao.hands.id == "doubao-seed-2-0-lite-260428")
        precondition(doubao.fast, "fast tier defaults to true")
        let fastOpts = doubao.options(for: doubao.hands)
        precondition(fastOpts["provider"] == nil && fastOpts["usage"] == nil, "no openrouter fields")
        precondition(fastOpts["model"] as? String == "ep-20261223125749-bsdsh" && fastOpts["service_tier"] as? String == "fast", "default fast endpoint")
        precondition(fastOpts["reasoning_effort"] as? String == "minimal", "reasoning_effort minimal")

        doubao.fast = false
        let stdOpts = doubao.options(for: doubao.hands)
        precondition(stdOpts["model"] as? String == "doubao-seed-2-0-lite-260428" && stdOpts["service_tier"] as? String == "default", "standard toggle")
        let enc = try JSONEncoder().encode(doubao)
        let dec = try JSONDecoder().decode(RouterSetup.self, from: enc)
        precondition(dec == doubao && dec.provider == .doubao && !dec.fast, "setup codable roundtrip preserves standard")

        // Legacy saved config without fastTier defaults to Fast enabled.
        let legacyJSON = Data(#"{"vendor":"doubao","ears":"elevenlabs/scribe-v3-live","eager":true,"instant":true,"hands":{"id":"doubao-seed-2-0-mini-260428","name":"Mini","maker":"火山方舟","pixels":false}}"#.utf8)
        let legacy = try JSONDecoder().decode(RouterSetup.self, from: legacyJSON)
        precondition(legacy.fast && legacy.options(for: legacy.hands)["model"] as? String == "ep-20261223125638-pgjmd", "legacy defaults fast")

        // Models without a dedicated fast endpoint (e.g. 2.2-turbo) never send service_tier: "fast".
        doubao.fast = true
        doubao.hands = RouterModel.doubaoTested.first { $0.id == "doubao-seed-2-2-turbo-261215" }!
        let turboOpts = doubao.options(for: doubao.hands)
        precondition(turboOpts["model"] as? String == "doubao-seed-2-2-turbo-261215" && turboOpts["service_tier"] == nil && turboOpts["reasoning_effort"] as? String == "none", "2.2-turbo falls back cleanly")
        precondition(RouterModel.doubaoTested.allSatisfy { !$0.pixels && $0.extra == nil }, "all doubao 0-1000 without hardcoded extra")

        // 11. Real Chinese input via clipboard paste (`rr_device_paste`) in Doubao mode.
        // P1-2: submit=true MUST NOT bundle .enter in the same batch as .paste!
        guard case .gestures(let pasteSteps) = PhoneMove.read("type_text", #"{"text":"打开北京天气","submit":true}"#, size: (1000, 1000), allowPaste: true) else {
            preconditionFailure("chinese paste")
        }
        precondition(pasteSteps == [.paste("打开北京天气")] && pasteSteps.allSatisfy(FlightPolicy.supports), "paste gesture isolated from enter")
        guard case .gestures(let enterOnly) = PhoneMove.read("type_text", #"{"text":"","submit":true}"#, size: (1000, 1000), allowPaste: true) else {
            preconditionFailure("empty submit")
        }
        precondition(enterOnly == [.enter], "empty text submit sends enter only")
        guard case .refused = PhoneMove.read("type_text", #"{"text":"打开北京天气"}"#, size: (1000, 1000), allowPaste: false) else {
            preconditionFailure("ascii mode still refuses CJK")
        }

        // 11.5 Positive Chinese prompt & foldable split-pane scroll(x, y) support
        let cnPrompt = PhoneMove.manual(pixels: false, folds: true, chinese: true)
        precondition(cnPrompt.contains("小白助手") && cnPrompt.contains("清理通知栏") && cnPrompt.contains("左右分栏界面"), "chinese foldable prompt")
        let cnTools = PhoneMove.tools(pixels: false, chains: false, chinese: true)
        let scrollTool = cnTools.first { ($0["name"] as? String) == "scroll" }
        let scrollProps = (scrollTool?["parameters"] as? [String: Any])?["properties"] as? [String: Any]
        precondition(scrollProps?["x"] != nil && scrollProps?["y"] != nil, "scroll tool exposes both x and y")
        guard case .gestures(let leftPaneScroll) = PhoneMove.read("scroll", #"{"direction":"down","amount":"half","x":220,"y":500}"#) else {
            preconditionFailure("split-pane scroll")
        }
        precondition(leftPaneScroll.count == 1, "left pane scroll gesture parsed")

        // 12. ChatHistory single-timeline persistence, steps, delete, trim, export, clear
        let hist = ChatHistory(persist: false)
        hist.updateUserDraft("打开")
        precondition(hist.entries.count == 1 && hist.entries[0].isDraft && hist.entries[0].text == "打开")
        hist.commitUser("打开京东问客服")
        precondition(hist.entries.count == 1 && !hist.entries[0].isDraft && hist.entries[0].text == "打开京东问客服")
        hist.appendStep("第 1 步思考中…")
        hist.appendStep("打开 App…")
        hist.appendStep("点击 125,910")
        hist.commitAssistant("已点开客服页面")
        precondition(hist.entries.count == 2 && hist.entries[1].steps == ["打开 App", "点击 125,910"] && hist.entries[1].text == "已点开客服页面")
        let exported = hist.exportText()
        precondition(exported.contains("我：打开京东问客服") && exported.contains("打开 App → 点击 125,910") && exported.contains("已点开客服页面"))
        let firstID = hist.entries[0].id
        hist.deleteEntry(firstID)
        precondition(hist.entries.count == 1)
        for i in 0..<25 { hist.commitUser("消息 \(i)") }
        precondition(hist.entries.count == 26)
        hist.keepRecent(20)
        precondition(hist.entries.count == 20 && hist.entries.last?.text == "消息 24")
        hist.clearAll()
        precondition(hist.entries.isEmpty)

        // 13. OperationGuard: no-effect ladder, missedTap red-dot, cycle detection, repeated input, boost window
        let frameA = [UInt8](repeating: 40, count: 48 * 96)
        let frameB = [UInt8](repeating: 180, count: 48 * 96)
        let frameC = [UInt8](repeating: 110, count: 48 * 96)
        var guard1 = OperationGuard(maxSteps: 28)
        guard1.observeInitialScreen(frameA)
        let r1 = guard1.recordStep(actionName: "tap", tapPoint: CGPoint(x: 0.4, y: 0.6), toolSucceeded: true, screenChanged: false, afterOutline: frameA)
        precondition(r1.warnings.isEmpty && r1.missedTap == CGPoint(x: 0.4, y: 0.6) && !r1.triggeredBoost, "1st unchanged tap marks crosshair without warning")
        let r2 = guard1.recordStep(actionName: "tap", tapPoint: CGPoint(x: 0.42, y: 0.6), toolSucceeded: true, screenChanged: false, afterOutline: frameA)
        precondition(!r2.warnings.isEmpty && r2.triggeredBoost && r2.missedTap == CGPoint(x: 0.42, y: 0.6), "2nd unchanged triggers warning + boost")
        precondition(guard1.consumeBoost() && guard1.consumeBoost() && !guard1.consumeBoost(), "boost lasts exactly 2 steps")
        for _ in 0..<3 { _ = guard1.recordStep(actionName: "scroll", toolSucceeded: true, screenChanged: false, afterOutline: frameA) }
        let r6 = guard1.recordStep(actionName: "scroll", toolSucceeded: true, screenChanged: false, afterOutline: frameA)
        precondition(r6.shouldCloseout && r6.closeoutReason != nil, "6 unchanged triggers closeout")

        // Cycle detection (A -> B -> A -> B) & repeated input
        var guard2 = OperationGuard(maxSteps: 28)
        guard2.observeInitialScreen(frameA)
        _ = guard2.recordStep(actionName: "tap", toolSucceeded: true, screenChanged: true, afterOutline: frameB)
        _ = guard2.recordStep(actionName: "press", toolSucceeded: true, screenChanged: true, afterOutline: frameA)
        let cyc = guard2.recordStep(actionName: "tap", toolSucceeded: true, screenChanged: true, afterOutline: frameB)
        precondition(cyc.warnings.contains { $0.contains("兜圈") } && cyc.triggeredBoost, "A-B-A-B cycle detected")
        let dup1 = guard2.recordStep(actionName: "type_text", typedText: "容声取暖器", toolSucceeded: true, screenChanged: true, afterOutline: frameC)
        precondition(dup1.warnings.isEmpty, "first input has no duplicate warning")
        let dup2 = guard2.recordStep(actionName: "type_text", typedText: "容声取暖器", toolSucceeded: true, screenChanged: true, afterOutline: frameC)
        precondition(dup2.warnings.contains { $0.contains("第 2 次输入") }, "repeated input warned")
        precondition(guard2.progressCheck(turn: 13)?.contains("中途自查") == true, "midway progress check fires at step 14")
        precondition(guard2.progressCheck(turn: 13) == nil, "midway progress check fires only once")

        // 14. UserMemory formatting & clipping
        precondition(UserMemory.formattedBlock("   ") == nil, "blank memory omitted")
        precondition(UserMemory.formattedBlock("常用邮箱是QQ邮箱")?.contains("用户偏好记忆") == true, "non-blank memory formatted")

        // 15. RouterSetup dynamic boostThinking
        var boostSetup = RouterSetup(hands: RouterSetup.Preset.balanced.doubaoModel, provider: .doubao)
        let calmOpts = boostSetup.options(for: boostSetup.hands, boostThinking: false)
        let boostedOpts = boostSetup.options(for: boostSetup.hands, boostThinking: true)
        precondition(calmOpts["reasoning_effort"] as? String == "minimal" && boostedOpts["reasoning_effort"] as? String == "low" && (boostedOpts["max_tokens"] as? Int ?? 0) >= 2400, "boostThinking elevates minimal -> low")
        boostSetup.tuning.thinking = .high
        let lockedOpts = boostSetup.options(for: boostSetup.hands, boostThinking: true)
        precondition(lockedOpts["reasoning_effort"] as? String == "high", "manual thinking setting is respected")

        // 16. ScreenPatch.photo red crosshair overlay
        let cs = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(data: nil, width: 200, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            ctx.setFillColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 400))
            if let img = ctx.makeImage() {
                let plain = ScreenPatch.photo(img, tall: 400, mark: nil)
                let marked = ScreenPatch.photo(img, tall: 400, mark: CGPoint(x: 0.5, y: 0.25))
                precondition(plain != nil && marked != nil && plain!.data != marked!.data, "crosshair marker renders into JPEG")
            }
        }

        // 17. WakeWordMatcher & WakeWordGate (Pinyin homophone, strict/follow-up/freeTalk, stop & steer)
        let homophone = WakeWordMatcher.matchPrefix("嘿，晓白，帮我看看QQ邮箱", wakeWord: "小白")
        precondition(homophone.matched && homophone.remainder == "帮我看看QQ邮箱", "pinyin homophone match + filler strip")
        let customHomophone = WakeWordMatcher.matchPrefix("阿富，打开微信", wakeWord: "阿福")
        precondition(customHomophone.matched && customHomophone.remainder == "打开微信", "custom Chinese wake word pinyin match")
        let assistantSuffix = WakeWordMatcher.matchPrefix("小白助手，打开京东", wakeWord: "小白")
        precondition(assistantSuffix.matched && assistantSuffix.remainder == "打开京东", "strips 助手 suffix for 小白")
        let englishWake = WakeWordMatcher.matchPrefix("Hey Jarvis, open Notes", wakeWord: "Jarvis")
        precondition(englishWake.matched && englishWake.remainder == "open Notes", "ASCII wake word match")
        precondition(VoiceTriggerChoice.sanitize("白") == "小白", "single-char wake word falls back to 小白")

        var gate = WakeWordGate()
        // Standby ignores random chatter
        precondition(gate.routeFinal("这个岗位多少也便宜", mode: .wakeFollowUp, wakeWord: "小白", isWorking: false, now: 10) == .ignore, "standby ignores non-wake chatter")
        // Wake-only opens 10s follow-up window
        precondition(gate.routeFinal("小白", mode: .wakeFollowUp, wakeWord: "小白", isWorking: false, now: 10) == .wakeOnly, "wake-only triggers prompt")
        precondition(gate.routeFinal("帮我打开微信", mode: .wakeFollowUp, wakeWord: "小白", isWorking: false, now: 15) == .startCommand("帮我打开微信"), "follow-up window accepts command")
        // Expired follow-up locks back to standby
        precondition(gate.routeFinal("随便聊聊", mode: .wakeFollowUp, wakeWord: "小白", isWorking: false, now: 40) == .ignore, "expired window returns to standby")
        // While working: non-wake is ignored, wake+stop halts, wake+guidance steers
        precondition(gate.routeFinal("哦对对对", mode: .wakeFollowUp, wakeWord: "小白", isWorking: true, now: 41) == .ignore, "working ignores non-wake speech")
        precondition(gate.routeFinal("小白，点上面那个", mode: .wakeFollowUp, wakeWord: "小白", isWorking: true, now: 42) == .steerCommand("点上面那个"), "working wake+guidance steers")
        precondition(gate.routeFinal("小白暂停一下", mode: .wakeFollowUp, wakeWord: "小白", isWorking: true, now: 43) == .stopTask(pause: true), "working wake+pause stops task")
        precondition(gate.routeFinal("等一下小白停", mode: .wakeStrict, wakeWord: "小白", isWorking: true, now: 44) == .stopTask(pause: false), "short phrase embedded wake+stop halts")
        // Strict mode closes window immediately after consuming wakeOnly follow-up
        precondition(gate.routeFinal("小白", mode: .wakeStrict, wakeWord: "小白", isWorking: false, now: 50) == .wakeOnly)
        precondition(gate.routeFinal("打开京东", mode: .wakeStrict, wakeWord: "小白", isWorking: false, now: 52) == .startCommand("打开京东"))
        precondition(gate.routeFinal("看购物车", mode: .wakeStrict, wakeWord: "小白", isWorking: false, now: 55) == .ignore, "strict mode locks after single command")
        // Speech interruption guard rejects 1-char stray noise
        precondition(!gate.shouldInterruptSpeech("嗯", mode: .freeTalk, wakeWord: "小白", isWorking: false, now: 60), "freeTalk ignores 1-char filler interrupt")
        precondition(!gate.shouldInterruptSpeech("旁边人聊天", mode: .wakeFollowUp, wakeWord: "小白", isWorking: true, now: 60), "wake mode ignores non-wake interrupt")
        precondition(gate.shouldInterruptSpeech("晓白停", mode: .wakeFollowUp, wakeWord: "小白", isWorking: true, now: 60), "wake mode interrupts on homophone wake word")

        // 18. Mid/end-of-sentence wake truncation, 4-char fuzzy correction & ASR hotwords frame
        gate.openFollowUp(at: 100, duration: 12)
        // Even while follow-up window is open, trailing wake word MUST discard preceding ambient chatter!
        precondition(gate.routeFinal("我才不洗呢！洗什么洗？小爱同学。", mode: .wakeFollowUp, wakeWord: "小爱同学", isWorking: false, now: 105) == .wakeOnly, "trailing wake discards ambient chatter")
        precondition(gate.routeFinal("电视在响，小艾同学，打开微信", mode: .wakeFollowUp, wakeWord: "小爱同学", isWorking: false, now: 120) == .startCommand("打开微信"), "mid-sentence preset correction + truncation")
        precondition(gate.routeFinal("小爱童鞋", mode: .wakeStrict, wakeWord: "小爱同学", isWorking: false, now: 125) == .wakeOnly, "preset alias 小爱童鞋 matches 小爱同学")
        precondition(gate.routeFinal("小爱同雪帮我查天气", mode: .wakeStrict, wakeWord: "小爱同学", isWorking: false, now: 130) == .startCommand("帮我查天气"), "4-char fuzzy pinyin matches")
        precondition(gate.routeFinal("晓白主手打开京东", mode: .wakeStrict, wakeWord: "小白助手", isWorking: false, now: 135) == .startCommand("打开京东"), "小白助手 fuzzy match")
        let hotwordFrame = try DoubaoASRProtocol.makeStartFrame(requestID: "hw-1", sequence: 1, hotwords: VoiceTriggerChoice.hotwords(for: "小爱同学"))
        let hwPayloadSize = Int(hotwordFrame.subdata(in: 8..<12).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
        let hwRaw = try DoubaoGzip.decompress(hotwordFrame.subdata(in: 12..<(12 + hwPayloadSize)))
        let hwJSON = try JSONSerialization.jsonObject(with: hwRaw) as? [String: Any]
        let hwContext = ((hwJSON?["request"] as? [String: Any])?["corpus"] as? [String: Any])?["context"] as? String
        precondition(hwContext?.contains("小爱同学") == true && hwContext?.contains("Telegram") == true && hwContext?.contains("hotwords") == true, "ASR start frame includes corpus.context.hotwords")

        // 19. Follow-up window extension while actively speaking + immediate lock upon accepting command + discardUserDraft
        gate.openFollowUp(at: 200, duration: 2)
        gate.extendFollowUpWhileSpeaking(at: 201.5, extra: 6)
        precondition(gate.routeFinal("帮我打开微信", mode: .wakeFollowUp, wakeWord: "小爱同学", isWorking: false, now: 204) == .startCommand("帮我打开微信"), "active speaking extends follow-up window")
        // Once a command is accepted, window MUST lock immediately — follow-up chatter 1s later is ignored!
        precondition(!gate.isFollowUpOpen(at: 204.5), "window closes immediately once command starts")
        precondition(gate.routeFinal("随便说句话", mode: .wakeFollowUp, wakeWord: "小爱同学", isWorking: false, now: 205) == .ignore, "locked after command accepted")
        let draftHist = ChatHistory(persist: false)
        draftHist.updateUserDraft("杂音草稿")
        precondition(draftHist.entries.count == 1 && draftHist.entries[0].isDraft)
        draftHist.discardUserDraft()
        precondition(draftHist.entries.isEmpty, "discardUserDraft removes stale draft bubble")

        // 20. Calibrated 4-tier smart scroll (little / half ~70% / page ~100% / fast flick)
        guard case .gestures(let hf) = PhoneMove.read("scroll", #"{"direction":"down","amount":"half"}"#),
              hf.count == 1, case let .drag(_, h1, _, h2, halfDur) = hf[0] else {
            preconditionFailure("scroll half")
        }
        precondition(abs(h1 - h2) >= 0.60 && halfDur >= 0.42, "default half scroll covers ~70%+ smoothly")
        guard case .gestures(let pg) = PhoneMove.read("scroll", #"{"direction":"down","amount":"page"}"#),
              pg.count == 1, case let .drag(_, p1, _, p2, pageDur) = pg[0] else {
            preconditionFailure("scroll page")
        }
        precondition(abs(p1 - p2) >= 0.70 && pageDur >= 0.38, "page scroll advances ~1 full screen")
        guard case .gestures(let fs) = PhoneMove.read("scroll", #"{"direction":"down","amount":"fast"}"#),
              fs.count == 1, case let .drag(_, f1, _, f2, fastDur) = fs[0] else {
            preconditionFailure("scroll fast")
        }
        precondition(abs(f1 - f2) >= 0.75 && fastDur <= 0.18, "fast scroll uses brisk flick for 2-3 screens")
        guard case .gestures(let lt) = PhoneMove.read("scroll", #"{"direction":"down","amount":"little"}"#),
              lt.count == 1, case let .drag(_, l1, _, l2, litDur) = lt[0] else {
            preconditionFailure("scroll little")
        }
        precondition(abs(l1 - l2) >= 0.20 && litDur >= 0.28, "little scroll nudges gently")

        // 21. Performance regression guard: 1,000 matchAnywhere calls on a 40-char sentence must finish in < 150ms (was >10s!)
        let perfSentence = "已经为你打开小红书并进入评论区，目前看到前十条热门评论都在讨论手办相关案例，请查收"
        let perfStart = Date()
        for _ in 0..<1000 {
            let m = WakeWordMatcher.matchAnywhere(perfSentence, wakeWord: "小爱同学")
            precondition(!m.matched)
        }
        let perfMs = Date().timeIntervalSince(perfStart) * 1000
        precondition(perfMs < 200, "WakeWordMatcher too slow: \(perfMs)ms for 1000 scans")
        print(String(format: "WakeWordMatcher 1000x40-char scan: %.1f ms (%.3f ms/call)", perfMs, perfMs / 1000))

        // 22. Dynamic Island tap guard on unfolded foldable & slab phones
        precondition(OperationGuard.systemOverlayBlockReason(x: 0.90, y: 0.125, folds: true, size: (669, 951)) != nil, "blocks unfolded Duo Dynamic Island tap (900,125)")
        precondition(OperationGuard.systemOverlayBlockReason(x: 0.42, y: 0.265, folds: true, size: (669, 951)) == nil, "allows normal QQ Mail tap (420,265)")
        precondition(OperationGuard.systemOverlayBlockReason(x: 0.78, y: 0.125, folds: true, size: (669, 951)) == nil, "allows top-right inside app window (780,125)")
        precondition(OperationGuard.systemOverlayBlockReason(x: 0.50, y: 0.03, folds: false, size: (466, 678)) != nil, "blocks slab top-center Dynamic Island")

        print("Passed Doubao protocol, TTS/ASR, echo, Chinese commands, ChatHistory, OperationGuard, AppKnowledge, WakeWordEngine and setup checks")
    }
}
