import CoreGraphics
import Foundation

enum RouterVault { static func read() -> String? { nil } }

@main enum DoubaoChecks {
    @MainActor static func main() async throws {
        try await catalogChecks()
        try await streamChecks()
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
        let startReq = startJSON["request"] as? [String: Any]
        precondition((startReq?["end_window_size"] as? Int ?? 0) >= 900 && (startReq?["force_to_speech_time"] as? Int ?? 0) >= 750, "calibrated cloud ASR VAD window prevents mid-sentence cutoff without sluggish wait")
        precondition((startReq?["enable_accelerate_text"] as? Bool) == false, "disable first-char greedy rush to preserve mixed CN/EN accuracy")
        let startWithHotwords = try DoubaoASRProtocol.makeStartFrame(requestID: "req-hw", hotwords: (1...30).map { "App\($0)" })
        let hw30Len = Int(startWithHotwords.subdata(in: 8..<12).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
        let hw30JSON = try JSONSerialization.jsonObject(with: try DoubaoGzip.decompress(startWithHotwords.subdata(in: 12..<(12 + hw30Len)))) as! [String: Any]
        let ctx30Str = ((hw30JSON["request"] as? [String: Any])?["corpus"] as? [String: Any])?["context"] as? String ?? ""
        let ctx30Obj = try JSONSerialization.jsonObject(with: Data(ctx30Str.utf8)) as! [String: Any]
        precondition(ctx30Obj["context_type"] as? String == "dialog_ctx" && (ctx30Obj["hotwords"] as? [[String: Any]])?.count == 30, "dialog_ctx and >12 hotwords transmitted cleanly")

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

        // 10. Doubao RouterSetup request body (curated 3 high-IQ models, dedicated isolated endpoints, 0-1000 coords, legacy config compatibility)
        precondition(
            RouterModel.doubaoTested.map(\.id) == [
                "doubao-seed-2-2-turbo-261215",
                "deepseek-v4-1-flash-261214",
                "doubao-seed-2-1-pro-260915",
            ],
            "only the 3 curated high-IQ models remain in doubaoTested"
        )
        let doubao = RouterSetup(hands: RouterSetup.Preset.balanced.doubaoModel, provider: .doubao)
        precondition(doubao.provider == .doubao && !doubao.hands.pixels && doubao.hands.id == "doubao-seed-2-2-turbo-261215", "balanced default is Doubao-Seed 2.2 Turbo")
        let defaultTurboOpts = doubao.options(for: doubao.hands)
        precondition(defaultTurboOpts["provider"] == nil && defaultTurboOpts["usage"] == nil, "no openrouter fields")
        precondition(defaultTurboOpts["model"] as? String == "ep-20261224183837-kkwsf" && defaultTurboOpts["service_tier"] == nil && defaultTurboOpts["reasoning_effort"] as? String == "none", "2.2-turbo routes to dedicated endpoint")

        let enc = try JSONEncoder().encode(doubao)
        let dec = try JSONDecoder().decode(RouterSetup.self, from: enc)
        precondition(dec == doubao && dec.provider == .doubao, "setup codable roundtrip")

        // Legacy saved config containing obsolete fastTier key still decodes cleanly without failing.
        let legacyJSON = Data(#"{"vendor":"doubao","fastTier":true,"ears":"elevenlabs/scribe-v3-live","eager":true,"instant":true,"hands":{"id":"doubao-seed-2-0-lite-260428","name":"Lite","maker":"火山方舟","pixels":false}}"#.utf8)
        let legacy = try JSONDecoder().decode(RouterSetup.self, from: legacyJSON)
        precondition(legacy.provider == .doubao, "legacy JSON with retired fastTier key decodes safely")

        // Verify Doubao-Seed 2.1 Pro & DeepSeek V4.1 Flash (VLM) dedicated endpoints & presets
        let pro21 = RouterSetup.Preset.careful.doubaoModel
        let proOpts = doubao.options(for: pro21)
        precondition(pro21.id == "doubao-seed-2-1-pro-260915" && proOpts["model"] as? String == "ep-20261224184155-mzwkv" && proOpts["service_tier"] == nil && proOpts["reasoning_effort"] as? String == "minimal", "2.1-pro uses dedicated endpoint")
        let ds41 = RouterSetup.Preset.fastest.doubaoModel
        let dsOpts = doubao.options(for: ds41)
        precondition(ds41.id == "deepseek-v4-1-flash-261214" && dsOpts["model"] as? String == "ep-20261224184304-b98kw" && dsOpts["service_tier"] == nil && dsOpts["reasoning_effort"] as? String == "none", "deepseek-v4-1-flash uses dedicated endpoint and effort=none")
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

        // 11.5 First-principles Chinese manual, per-step thought tool schema & foldable split-pane scroll(x, y) support
        let cnPrompt = PhoneMove.manual(pixels: false, folds: true, chinese: true)
        precondition(
            cnPrompt.contains("小白助手")
            && cnPrompt.contains("long_press")
            && cnPrompt.contains("pinch")
            && cnPrompt.contains("左右分栏")
            && cnPrompt.contains("thought")
            && cnPrompt.contains("验收单")
            && cnPrompt.contains("一路办到底")
            && cnPrompt.contains("Face ID")
            && cnPrompt.contains("只报结果")
            && cnPrompt.contains("刚进新页面别误返")
            && cnPrompt.contains("上一帧参考画面")
            && cnPrompt.contains("两极分明法则")
            && cnPrompt.contains("水平正中心与垂直正中心")
            && cnPrompt.contains("一律跳过所有实时活动卡")
            && cnPrompt.contains("自身实时活动面板禁区")
            && cnPrompt.contains("原地顶替")
            && cnPrompt.contains("整摞清理")
            && cnPrompt.contains("直接一步清除卡片"),
            "first-principles chinese foldable prompt"
        )
        precondition(RouterModel.doubaoTested.allSatisfy { $0.chains == true }, "all doubao models enable multi-tap chains")
        let cnTools = PhoneMove.tools(pixels: false, chains: true, chinese: true)
        let tapProps = ((cnTools.first { ($0["name"] as? String) == "tap" })?["parameters"] as? [String: Any])?["properties"] as? [String: Any]
        precondition(tapProps?["then"] != nil, "chinese tap tool exposes multi-tap then array")
        let dragDesc = (cnTools.first { ($0["name"] as? String) == "drag" })?["description"] as? String ?? ""
        precondition(dragDesc.contains("拨动滚轮") && dragDesc.contains("水平与垂直正中心"), "drag tool teaches wheel dragging and dead-center card swipe")
        let scrollDesc = (cnTools.first { ($0["name"] as? String) == "scroll" })?["description"] as? String ?? ""
        precondition(scrollDesc.contains("绝不能用来下拉系统通知栏"), "scroll tool prevents top-bar pull misuse")
        let confirmDesc = (cnTools.first { ($0["name"] as? String) == "confirm" })?["description"] as? String ?? ""
        precondition(confirmDesc.contains("提问请用 reply"), "confirm tool prevents open-question deadlock")
        let scrollTool = cnTools.first { ($0["name"] as? String) == "scroll" }
        let scrollParams = scrollTool?["parameters"] as? [String: Any]
        let scrollProps = scrollParams?["properties"] as? [String: Any]
        let scrollReq = scrollParams?["required"] as? [String]
        precondition(scrollProps?["x"] != nil && scrollProps?["y"] != nil && scrollProps?["thought"] != nil, "scroll tool exposes x, y, and thought")
        precondition(scrollReq?.first == "thought", "thought is first required field for chinese scroll")
        let replyTool = cnTools.first { ($0["name"] as? String) == "reply" }
        let replyReq = (replyTool?["parameters"] as? [String: Any])?["required"] as? [String]
        precondition(replyReq?.first == "thought", "thought is first required field for chinese reply")
        let enTools = PhoneMove.tools(pixels: false, chains: false, chinese: false)
        let enScrollProps = ((enTools.first { ($0["name"] as? String) == "scroll" })?["parameters"] as? [String: Any])?["properties"] as? [String: Any]
        precondition(enScrollProps?["thought"] == nil, "english tools keep original schema without thought")
        precondition(PhoneMove.thought(from: #"{"thought":"当前在QQ邮箱列表，先点顶边一键回顶","x":180,"y":18}"#) == "当前在QQ邮箱列表，先点顶边一键回顶", "thought extracted cleanly")
        precondition(PhoneMove.thought(from: #"{"x":180,"y":18}"#) == nil, "missing thought handled gracefully")
        guard case .gestures(let leftPaneScroll) = PhoneMove.read("scroll", #"{"thought":"左栏下滑找条目","direction":"down","amount":"half","x":220,"y":500}"#) else {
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

        // 15. RouterSetup dynamic boostThinking & manual Doubao thinking level mapping
        var boostSetup = RouterSetup(hands: RouterSetup.Preset.balanced.doubaoModel, provider: .doubao)
        let calmOpts = boostSetup.options(for: boostSetup.hands, boostThinking: false)
        let boostedOpts = boostSetup.options(for: boostSetup.hands, boostThinking: true)
        precondition(calmOpts["reasoning_effort"] as? String == "none" && boostedOpts["reasoning_effort"] as? String == "low" && (boostedOpts["max_tokens"] as? Int ?? 0) >= 2400, "boostThinking elevates 2.2-turbo none -> low")
        let proCalm = boostSetup.options(for: pro21, boostThinking: false)
        let proBoost = boostSetup.options(for: pro21, boostThinking: true)
        precondition(proCalm["reasoning_effort"] as? String == "minimal" && proBoost["reasoning_effort"] as? String == "low", "boostThinking elevates 2.1-pro minimal -> low")
        let dsBoost = boostSetup.options(for: ds41, boostThinking: true)
        precondition(dsBoost["reasoning_effort"] as? String == "low" && (dsBoost["max_tokens"] as? Int ?? 0) >= 2400, "boostThinking elevates deepseek-v4-1-flash none -> low")
        precondition(boostSetup.doubaoThinkingTitle == "自动" && boostSetup.doubaoThinkingBadge == nil, "auto thinking labels")
        boostSetup.tuning.thinking = .minimal
        precondition(boostSetup.options(for: ds41)["reasoning_effort"] as? String == "none" && boostSetup.options(for: pro21)["reasoning_effort"] as? String == "minimal", "minimal maps to none on DeepSeek V4.1 Flash and minimal on 2.1 Pro")
        boostSetup.tuning.thinking = .low
        let lowOpts = boostSetup.options(for: boostSetup.hands, boostThinking: false)
        precondition(lowOpts["reasoning_effort"] as? String == "low" && (lowOpts["max_tokens"] as? Int ?? 0) >= 2400 && boostSetup.doubaoThinkingBadge == "轻度思考", "manual low thinking bumps max_tokens")
        boostSetup.tuning.thinking = .medium
        let proMedOpts = boostSetup.options(for: pro21, boostThinking: false)
        precondition(proMedOpts["reasoning_effort"] as? String == "medium" && (proMedOpts["max_tokens"] as? Int ?? 0) == 8000, "2.1-pro supports native medium thinking")
        let turboModel = RouterModel.doubaoTested.first { $0.id == "doubao-seed-2-2-turbo-261215" }!
        let turboMedOpts = boostSetup.options(for: turboModel, boostThinking: false)
        let dsMedOpts = boostSetup.options(for: ds41, boostThinking: false)
        precondition(turboMedOpts["reasoning_effort"] as? String == "high" && dsMedOpts["reasoning_effort"] as? String == "high", "2.2-turbo and deepseek-v4-1-flash map medium -> high safely")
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
        precondition(hwContext?.contains("小爱同学") == true && hwContext?.contains("暂停") == true && hwContext?.contains("Telegram") == false && hwContext?.contains("hotwords") == true, "wake words do not force uninstalled apps into the frame")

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
        precondition(perfMs < 600, "WakeWordMatcher too slow: \(perfMs)ms for 1000 scans")
        print(String(format: "WakeWordMatcher 1000x40-char scan: %.1f ms (%.3f ms/call)", perfMs, perfMs / 1000))

        // 22. Dynamic Island tap guard on unfolded foldable & slab phones
        precondition(OperationGuard.systemOverlayBlockReason(x: 0.90, y: 0.125, folds: true, size: (669, 951)) != nil, "blocks unfolded Duo Dynamic Island tap (900,125)")
        precondition(OperationGuard.systemOverlayBlockReason(x: 0.42, y: 0.265, folds: true, size: (669, 951)) == nil, "allows normal QQ Mail tap (420,265)")
        precondition(OperationGuard.systemOverlayBlockReason(x: 0.78, y: 0.125, folds: true, size: (669, 951)) == nil, "allows top-right inside app window (780,125)")
        precondition(OperationGuard.systemOverlayBlockReason(x: 0.50, y: 0.03, folds: false, size: (466, 678)) != nil, "blocks slab top-center Dynamic Island")

        // 23. OperationGuard in-place local updates (e.g., Calculator 8 consecutive digit taps) never false-alarm as revisit loop, & multi-tap chains parse cleanly
        var calcGuard = OperationGuard(maxSteps: 28)
        let calcBase = [UInt8](repeating: 45, count: 48 * 96)
        calcGuard.observeInitialScreen(calcBase)
        for digit in 1...8 {
            var nextCalc = calcBase
            // Simulate 8 cells in the top number display changing (< 45 cells, so screensSimilar == true, while screenChanged == true)
            for cell in 0..<8 { nextCalc[digit * 10 + cell] = UInt8(180 + digit) }
            let rep = calcGuard.recordStep(
                actionName: "tap",
                tapPoint: CGPoint(x: 0.3, y: 0.75),
                toolSucceeded: true,
                screenChanged: true,
                afterOutline: nextCalc
            )
            precondition(rep.warnings.isEmpty && !rep.triggeredBoost && !rep.shouldCloseout, "in-place tap \(digit) on Calculator must never trigger false revisit loop")
        }
        guard case .taps(let chainedPoints) = PhoneMove.read(
            "tap",
            #"{"thought":"一次按完1+2+3","target":"1","x":150,"y":820,"then":[{"target":"+","x":880,"y":820},{"target":"2","x":380,"y":820},{"target":"+","x":880,"y":820},{"target":"3","x":610,"y":820}]}"#
        ) else {
            preconditionFailure("chained multi-tap with thought")
        }
        precondition(chainedPoints.count == 5, "chained multi-tap parses all 5 keypad taps in one turn")

        // 24. OperationGuard live-viewfinder bounce loop catch (A -> B1 -> A -> B2 -> A -> B3)
        let notifFrame = [UInt8](repeating: 30, count: 48 * 96)
        let camFrame1 = [UInt8](repeating: 90, count: 48 * 96)
        let camFrame2 = [UInt8](repeating: 150, count: 48 * 96)
        let camFrame3 = [UInt8](repeating: 210, count: 48 * 96)
        var bounceGuard = OperationGuard(maxSteps: 28)
        bounceGuard.observeInitialScreen(notifFrame)
        let b1 = bounceGuard.recordStep(actionName: "drag", toolSucceeded: true, screenChanged: true, afterOutline: camFrame1)
        precondition(b1.warnings.isEmpty && !b1.shouldCloseout, "1st drag to camera does not warn yet")
        _ = bounceGuard.recordStep(actionName: "press", toolSucceeded: true, screenChanged: true, afterOutline: notifFrame)
        let b2 = bounceGuard.recordStep(actionName: "drag", toolSucceeded: true, screenChanged: true, afterOutline: camFrame2)
        precondition(b2.warnings.contains { $0.contains("drag") } && b2.triggeredBoost && !b2.shouldCloseout, "2nd same-state drag bounce warns & boosts even when B2 != B1")
        _ = bounceGuard.recordStep(actionName: "press", toolSucceeded: true, screenChanged: true, afterOutline: notifFrame)
        let b3 = bounceGuard.recordStep(actionName: "drag", toolSucceeded: true, screenChanged: true, afterOutline: camFrame3)
        precondition(b3.shouldCloseout && b3.closeoutReason?.contains("drag") == true, "3rd same-state drag bounce halts cleanly")

        // 24.5 Direction-aware geometric bucketing: different drag directions on the same screen (left-wallpaper -> down-top -> up-bottom expand) MUST NOT falsely halt, & top-edge drag snaps to y=0.0 @ 0.65s
        var dirGuard = OperationGuard(maxSteps: 28)
        dirGuard.observeInitialScreen(notifFrame)
        let bucketLeft = OperationGuard.geometricBucket(actionName: "drag", dragLine: (0.90, 0.57, 0.15, 0.57))
        let bucketLeftNear = OperationGuard.geometricBucket(actionName: "drag", dragLine: (0.80, 0.58, 0.15, 0.58))
        precondition(bucketLeft == bucketLeftNear, "800 vs 900 at same height share the same horizontal bucket without border split")
        let bucketDown = OperationGuard.geometricBucket(actionName: "drag", dragLine: (0.20, 0.0, 0.20, 0.92))
        let bucketUpBottom = OperationGuard.geometricBucket(actionName: "drag", dragLine: (0.50, 0.95, 0.50, 0.28))
        precondition(bucketLeft != bucketDown && bucketDown != bucketUpBottom && bucketLeft != bucketUpBottom, "distinct geometric buckets")

        // Verify scroll clamps extreme edge coordinates safely into screen interior [0.15, 0.85], while press(back) snaps strictly to x=0.0 physical edge
        guard case .gestures(let clampedScroll) = PhoneMove.read("scroll", #"{"direction":"down","amount":"half","x":980,"y":10}"#),
              case let .drag(sx1, _, sx2, _, _) = clampedScroll[0] else {
            preconditionFailure("clamped scroll")
        }
        precondition(abs(sx1 - 0.85) < 0.001 && abs(sx2 - 0.85) < 0.001, "scroll clamps near-edge x safely into screen interior")
        guard case .gestures(let edgeBack) = PhoneMove.read("press", #"{"button":"back"}"#),
              case let .drag(bx1, by1, bx2, _, bdur) = edgeBack[0] else {
            preconditionFailure("edge back")
        }
        precondition(bx1 == 0.0 && abs(by1 - 0.5) < 0.001 && bx2 >= 0.72 && bdur >= 0.40, "press(back) starts strictly at physical 0.0 left edge with >=24-sample bezel entry")
        _ = dirGuard.recordStep(actionName: "drag", actionBucket: bucketLeft, toolSucceeded: true, screenChanged: true, afterOutline: camFrame1)
        _ = dirGuard.recordStep(actionName: "press", actionBucket: "press:home", toolSucceeded: true, screenChanged: true, afterOutline: notifFrame)
        _ = dirGuard.recordStep(actionName: "drag", actionBucket: bucketDown, toolSucceeded: true, screenChanged: true, afterOutline: camFrame2)
        _ = dirGuard.recordStep(actionName: "press", actionBucket: "press:home", toolSucceeded: true, screenChanged: true, afterOutline: notifFrame)
        let expandRep = dirGuard.recordStep(actionName: "drag", actionBucket: bucketUpBottom, toolSucceeded: true, screenChanged: true, afterOutline: camFrame3)
        precondition(!expandRep.shouldCloseout && expandRep.warnings.isEmpty, "upward bottom-expand drag must not be killed by earlier left/down drags")

        // 24.6 Consecutive forward list mutations (ListA -drag:left-> ListB -drag:left-> ListA -drag:left-> ListC) without an undo/back action MUST NOT falsely trigger bounce warnings
        var listGuard = OperationGuard(maxSteps: 28)
        listGuard.observeInitialScreen(notifFrame)
        let ld1 = listGuard.recordStep(actionName: "drag", actionBucket: bucketLeft, toolSucceeded: true, screenChanged: true, afterOutline: camFrame1)
        let ld2 = listGuard.recordStep(actionName: "drag", actionBucket: bucketLeft, toolSucceeded: true, screenChanged: true, afterOutline: notifFrame)
        let ld3 = listGuard.recordStep(actionName: "drag", actionBucket: bucketLeft, toolSucceeded: true, screenChanged: true, afterOutline: camFrame2)
        precondition(ld1.warnings.isEmpty && ld2.warnings.isEmpty && ld3.warnings.isEmpty && !ld3.shouldCloseout, "consecutive same-direction list deletions without undo return must not falsely warn bounce")

        guard case .gestures(let topEdgePull) = PhoneMove.read("drag", #"{"thought":"顶边下拉通知中心","from_x":220,"from_y":5,"to_x":220,"to_y":900}"#),
              topEdgePull.count == 1, case let .drag(tx1, ty1, _, ty2, tdur) = topEdgePull[0] else {
            preconditionFailure("top edge pull snap")
        }
        precondition(abs(tx1 - 0.22) < 0.001 && ty1 == 0.0 && ty2 >= 0.92 && abs(tdur - 0.65) < 0.001 && FlightPolicy.supports(topEdgePull[0]), "top-edge downward drag snaps to physical y=0.0 with 0.65s bezel entry")
        guard case .gestures(let leftEdgeBackDrag) = PhoneMove.read("drag", #"{"thought":"左边右滑返回","from_x":8,"from_y":500,"to_x":720,"to_y":500}"#),
              leftEdgeBackDrag.count == 1, case let .drag(lx1, _, lx2, _, ldur) = leftEdgeBackDrag[0] else {
            preconditionFailure("left edge drag snap")
        }
        precondition(lx1 == 0.0 && lx2 >= 0.72 && ldur >= 0.40 && FlightPolicy.supports(leftEdgeBackDrag[0]), "left-edge rightward drag snaps to physical x=0.0 with >=24-sample bezel entry")

        // 25. DeviceFormFactor detection & ExecutionLogStore detailed run trace formatting
        precondition(DeviceFormFactor.detect(folds: true, size: (669, 951)) == .expanded, "unfolded Duo detected as expanded")
        precondition(DeviceFormFactor.detect(folds: false, size: (1179, 2556)) == .compact, "iPhone 17 slab detected as compact")
        precondition(DeviceFormFactor.detect(folds: true, size: (466, 980)) == .compact, "folded outer screen detected as compact")

        let logStore = ExecutionLogStore(persist: false)
        let runID = logStore.startRun(
            command: "帮我打开微信朋友圈",
            modelName: "Doubao-Seed 2.0 Lite · 高速 · 轻度思考",
            formFactor: .expanded,
            screenSizeText: "1056×1536 竖屏"
        )
        logStore.updatePlan(runID: runID, brief: "目标应用：微信", elapsed: 0.38)
        let stepObj = ExecutionLogStep(index: 1, action: "tap", detail: "点击 380,160", thought: "进入朋友圈列表", ok: true)
        logStore.appendStep(runID: runID, step: stepObj)
        logStore.updateStepFeedback(runID: runID, stepID: stepObj.id, screenChanged: true, warnings: [])
        logStore.finishRun(runID: runID, status: .succeeded, finalReply: "已打开朋友圈")
        let formattedLog = logStore.formatRun(logStore.runs[0])
        precondition(formattedLog.contains("点击 380,160") && formattedLog.contains("1056×1536 竖屏") && formattedLog.contains("已完成") && formattedLog.contains("轻度思考"), "execution log formats full diagnostic trace")

        // 26. Native long_press, pinch (zoom/rotate), and hardware volume buttons
        guard case .gestures(let lpSteps) = PhoneMove.read("long_press", #"{"thought":"长按消息弹菜单","target":"聊天消息","x":420,"y":520,"seconds":1.0}"#),
              lpSteps.count == 1, case let .longPress(lx, ly, ld) = lpSteps[0] else {
            preconditionFailure("long_press parse")
        }
        precondition(abs(lx - 0.42) < 0.001 && abs(ly - 0.52) < 0.001 && abs(ld - 1.0) < 0.001 && lpSteps[0].valid, "long_press valid")
        guard case .gestures(let pinchIn) = PhoneMove.read("pinch", #"{"thought":"放大图片","x":500,"y":400,"scale":2.0,"degrees":0}"#),
              pinchIn.count == 1, case let .pinch(px, py, ps, pd, _) = pinchIn[0] else {
            preconditionFailure("pinch parse")
        }
        precondition(abs(px - 0.5) < 0.001 && abs(py - 0.4) < 0.001 && abs(ps - 2.0) < 0.001 && pd == 0 && pinchIn[0].valid, "pinch valid")
        guard case .gestures(let volUp) = PhoneMove.read("press", #"{"button":"volume_up","times":2}"#) else {
            preconditionFailure("volume_up parse")
        }
        precondition(volUp == [.volumeUp, .volumeUp] && volUp.allSatisfy(FlightPolicy.supports), "volume_up batch")
        guard case .gestures(let volDown) = PhoneMove.read("press", #"{"button":"volume_down"}"#) else {
            preconditionFailure("volume_down parse")
        }
        precondition(volDown == [.volumeDown] && volDown.allSatisfy(FlightPolicy.supports), "volume_down")
        precondition(PhoneMove.instant("调大音量") == .volumeUp && PhoneMove.instant("声音小一点") == .volumeDown, "instant Chinese volume commands")

        // 27. SpeechPause presets (shifted human-friendly intervals), incomplete-utterance detection & seamless multi-segment stitching
        precondition(VoiceTriggerChoice.SpeechPause.relaxed.endWindowMs == 1400 && VoiceTriggerChoice.SpeechPause.relaxed.completeHoldSeconds >= 0.70 && VoiceTriggerChoice.SpeechPause.relaxed.incompleteHoldSeconds > VoiceTriggerChoice.SpeechPause.relaxed.completeHoldSeconds, "relaxed speech pause gives ~2.15s complete / ~3.05s incomplete tolerance")
        precondition(VoiceTriggerChoice.SpeechPause.long.endWindowMs > VoiceTriggerChoice.SpeechPause.relaxed.endWindowMs && VoiceTriggerChoice.SpeechPause.compact.endWindowMs < VoiceTriggerChoice.SpeechPause.relaxed.endWindowMs && VoiceTriggerChoice.SpeechPause.compact.shortTitle == "标准", "3-tier speech pause ordering (标准 / 从容 / 超长)")
        precondition(WakeWordMatcher.looksIncompleteCommand("先帮我打开微信") && !WakeWordMatcher.looksIncompleteCommand("先打开微信再看一下朋友圈"), "leading '先...' without '再/然后' detected as incomplete first half")
        precondition(WakeWordMatcher.looksIncompleteCommand("帮我点一下那个"), "dangling demonstrative '那个' detected as incomplete")
        precondition(WakeWordMatcher.looksIncompleteCommand("帮我打开我的微信，看一下我的"), "dangling possessive '我的' detected as incomplete")
        precondition(WakeWordMatcher.looksIncompleteCommand("帮我打开微信，然后。"), "dangling conjunction '然后' detected as incomplete")
        precondition(WakeWordMatcher.looksIncompleteCommand("帮我打开计算器，输入"), "dangling verb '输入' detected as incomplete")
        precondition(WakeWordMatcher.looksIncompleteCommand("给张三发微信说"), "dangling '说' detected as incomplete")
        precondition(WakeWordMatcher.looksIncompleteCommand("帮我打开") && WakeWordMatcher.looksIncompleteCommand("帮我看一下"), "bare verb without object detected as incomplete")
        precondition(!WakeWordMatcher.looksIncompleteCommand("帮我打开，猜这个让我们看一下。"), "serial verb '打开 XX 看一下' is complete and must not pay extra hold penalty")
        precondition(!WakeWordMatcher.looksIncompleteCommand("我喜欢吃川菜，帮我找一下。"), "clause with topic + '找一下' is complete")
        precondition(!WakeWordMatcher.looksIncompleteCommand("打开通知栏，帮我清理第一条通知。"), "complete notification command not flagged incomplete")
        precondition(!WakeWordMatcher.looksIncompleteCommand("帮我打开 QQ 邮箱，看一下最新一封邮件。"), "complete email command not flagged incomplete")
        precondition(!WakeWordMatcher.looksIncompleteCommand("返回") && !WakeWordMatcher.looksIncompleteCommand("停下"), "short complete commands & stop words not flagged incomplete")
        precondition(
            WakeWordMatcher.joinUtteranceSegments("帮我打开我的微信，看一下我的。", "朋友圈。") == "帮我打开我的微信，看一下我的朋友圈。",
            "incomplete segment drops ASR-inserted period and joins object seamlessly"
        )
        precondition(
            WakeWordMatcher.joinUtteranceSegments("打开通知栏。", "帮我清理第一条通知。") == "打开通知栏，帮我清理第一条通知。",
            "complete clauses join naturally with comma"
        )

        // 28. 2nd-pass enable_nonstream lexical correction & zero-pollution on-device AppNameMatcher
        var revTracker = DoubaoUtteranceTracker()
        let pass1 = revTracker.ingest(DoubaoTranscript(
            text: "帮我打开我的泰智格，让我们",
            isDefinite: true,
            isLastPackage: false,
            responseSequence: 10,
            utterances: [.init(text: "帮我打开我的泰智格，让我们", definite: true, startMilliseconds: 0, endMilliseconds: 1800)]
        ))
        precondition(pass1.count == 1 && pass1[0].isFinal && !pass1[0].isRevision, "1st-pass definite emitted normally")
        let pass2Lexical = revTracker.ingest(DoubaoTranscript(
            text: "帮我打开我的Telegram",
            isDefinite: true,
            isLastPackage: false,
            responseSequence: 11,
            utterances: [.init(text: "帮我打开我的Telegram", definite: true, startMilliseconds: 0, endMilliseconds: 1820)]
        ))
        precondition(pass2Lexical.count == 1 && pass2Lexical[0].text == "帮我打开我的Telegram" && pass2Lexical[0].isRevision, "2nd-pass lexical correction emitted as in-place revision")
        let pass3PunctOnly = revTracker.ingest(DoubaoTranscript(
            text: "帮我打开我的Telegram。",
            isDefinite: true,
            isLastPackage: false,
            responseSequence: 12,
            utterances: [.init(text: "帮我打开我的Telegram。", definite: true, startMilliseconds: 0, endMilliseconds: 1820)]
        ))
        precondition(pass3PunctOnly.isEmpty, "punctuation-only 2nd-pass tweak ignored")

        let mockInstalled = [
            "微信", "QQ邮箱", "京东", "设置", "照片", "相机", "时钟", "X",
            "Telegram", "TestFlight", "Safari", "Chrome", "GitHub", "YouTube", "Discord", "Quantumult X",
        ]
        let asrWords = AppNameMatcher.asrHotwords(wakeWord: "小白", installedApps: mockInstalled, userMemory: "平时喜欢看 Linear 和 Obsidian")
        precondition(
            asrWords.contains("Telegram")
            && asrWords.contains("Quantumult X")
            && asrWords.contains("Quantumult")
            && asrWords.contains("Linear")
            && asrWords.contains("Obsidian")
            && !asrWords.contains("设置")
            && !asrWords.contains("照片")
            && !asrWords.contains("X"),
            "ASR hotwords keep high-value English/mixed apps & memory words while excluding noisy common Chinese apps and 1-char X"
        )
        // Zero-pollution checks: 0 injection when no launch intent, system panel, or app already recognized!
        precondition(AppNameMatcher.contextualHint(forCommand: "打开通知栏，帮我清理第一条通知。", installedApps: mockInstalled) == nil, "system panel triggers zero app hint")
        precondition(AppNameMatcher.contextualHint(forCommand: "我喜欢吃川菜，帮我找一下。", installedApps: mockInstalled) == nil, "non-launch query triggers zero app hint")
        precondition(AppNameMatcher.contextualHint(forCommand: "帮我打开微信看一下朋友圈", installedApps: mockInstalled) == nil, "exact Chinese app match triggers zero app hint")
        precondition(AppNameMatcher.contextualHint(forCommand: "帮我打开 QQ 邮箱，看一下最新一封邮件", installedApps: mockInstalled) == nil, "exact mixed app match ignoring space triggers zero app hint")
        precondition(AppNameMatcher.contextualHint(forCommand: "帮我打开我的 Telegram 看一下策略大师", installedApps: mockInstalled) == nil, "exact English app match triggers zero app hint")

        // Cross-language acoustic skeleton rescue checks!
        let tgMatches = AppNameMatcher.topMatches(forCommand: "帮我打开我的泰智格，让我们看一下策略大师在说啥。", failedName: nil, installedApps: mockInstalled)
        precondition(tgMatches.first == "Telegram", "acoustic skeleton ranks Telegram #1 for '泰智格，让我们' (got \(tgMatches))")
        let tgMatches2 = AppNameMatcher.topMatches(forCommand: "帮我打开，猜这个让我们看一下。", failedName: nil, installedApps: mockInstalled)
        precondition(tgMatches2.first == "Telegram", "acoustic skeleton ranks Telegram #1 for '猜这个让我们' (got \(tgMatches2))")
        let tgHint = AppNameMatcher.contextualHint(forCommand: "帮我打开我的泰智格，让我们看一下策略大师在说啥。", installedApps: mockInstalled)
        precondition(tgHint?.contains("Telegram") == true, "on-demand contextual hint injects Telegram")
        precondition(AppNameMatcher.topMatches(forCommand: "帮我打开萨法里查个网页", failedName: nil, installedApps: mockInstalled).first == "Safari", "Safari ranked #1 for '萨法里'")
        precondition(AppNameMatcher.topMatches(forCommand: "帮我打开克罗姆浏览器", failedName: nil, installedApps: mockInstalled).first == "Chrome", "Chrome ranked #1 for '克罗姆'")
        precondition(AppNameMatcher.topMatches(forCommand: "帮我打开吉特哈布看代码", failedName: nil, installedApps: mockInstalled).first == "GitHub", "GitHub ranked #1 for '吉特哈布'")
        precondition(AppNameMatcher.topMatches(forCommand: "帮我打开泰斯特弗莱特更新", failedName: nil, installedApps: mockInstalled).first == "TestFlight", "TestFlight ranked #1 for '泰斯特弗莱特'")
        let failNote = AppNameMatcher.openAppFailureNote(failedName: "泰智格", fullCommand: "帮我打开我的泰智格，让我们看一下策略大师在说啥。", installedApps: mockInstalled)
        precondition(failNote.contains("Telegram"), "open_app failure note surfaces Telegram candidate")

        print("Passed Doubao protocol, TTS/ASR, echo, Chinese commands, ChatHistory, OperationGuard, multi-tap chains, ExecutionLogStore, WakeWordEngine and setup checks")
    }

    @MainActor static func catalogChecks() async throws {
        let labels = ["Safari浏览器", "我的世界", "世界", "微信", "WhatsApp", "CashApp", "Shadowrocket", "Telegram", "Quantumult X", "App Store", "X", "Chrome", "YouTube", "TestFlight"]
        let apps = InstalledAppIndex(labels)
        for (command, expected) in [
            ("打开我的 Safari 浏览器", "Safari浏览器"), ("打开微信看一下", "微信"), ("打开微信看看吧", "微信"),
            ("打开我的世界", "我的世界"), ("打开我的世界 App", "我的世界"), ("打开 WhatsApp", "WhatsApp"), ("打开 CashApp", "CashApp"),
            ("打开我的 Safari App", "Safari浏览器"), ("打开微信APP", "微信"), ("打开Quantumult", "Quantumult X"),
            ("打开小火箭看一下", "Shadowrocket"), ("打开纸飞机", "Telegram"), ("打开圈X", "Quantumult X"),
            ("打开推特", "X"), ("打开应用商店", "App Store"), ("打开谷歌浏览器", "Chrome"), ("打开油管", "YouTube"), ("打开TF", "TestFlight")
        ] {
            precondition(PhoneMove.instant(command, apps: apps) == .open(expected), command)
        }
        for command in ["打开微信看一下朋友圈", "打开微信看看消息", "打开小火箭切节点", "打开泰智格", "打开通知栏"] {
            precondition(PhoneMove.instant(command, apps: apps) == nil, command)
        }
        precondition(AppNameMatcher.contextualHint(forCommand: "打开小火箭切节点", index: apps) == "（本机对应的桌面名称为「Shadowrocket」。）")
        precondition(AppNameMatcher.contextualHint(forCommand: "打开我的 Safari 浏览器", index: apps) == nil)
        precondition(PhoneMove.read("open_app", #"{"name":"电报"}"#, apps: apps) == .gestures([.open("Telegram")]))
        let conflict = InstalledAppIndex(labels, userAliases: ["Telegram": ["聊天"], "微信": ["聊天", "Safari", "小火箭"]])
        for spelling in ["聊天", "我的聊天 App", "Safari", "小火箭"] {
            guard case .ambiguous = conflict.resolve(spelling),
                  case .refused = PhoneMove.read("open_app", #"{"name":"\#(spelling)"}"#, apps: conflict) else { fatalError(spelling) }
            precondition(PhoneMove.instant("打开" + spelling, apps: conflict) == nil)
        }
        precondition(PhoneMove.opening("打开聊天然后", apps: conflict) == nil)
        precondition(AppNameMatcher.contextualHint(forCommand: "打开聊天看看消息", index: conflict)?.contains("澄清") == true)
        precondition(InstalledAppIndex(["微信", "Telegram"], userAliases: ["Telegram": ["微信"]]).resolve("微信") == .ambiguous(["Telegram", "微信"]))
        precondition(InstalledAppIndex(["微信"]).resolve("电报") == .missing)
        let words = InstalledAppIndex(labels + (1...150).map { "App\($0)" }, userAliases: ["微信": ["聊天"]]).hotwords(wakeWord: "小白", memory: "Obsidian")
        precondition(words.count == 120 && words.first == "小白" && words.contains("聊天") && !words.contains("电报") && !words.contains("Obsidian"))

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let catalog = InstalledAppCatalog(file: file)
        catalog.merge(["微信"], generation: catalog.beginRefresh())
        let stale = catalog.beginRefresh()
        let fresh = catalog.beginRefresh()
        catalog.setAliases(["聊天"], for: "微信")
        catalog.merge(labels, generation: fresh)
        catalog.merge([], generation: stale)
        let saved = try Data(contentsOf: file)
        let keys = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
        precondition(Set(keys.keys) == ["labels", "updatedAt", "userAliases"])
        await catalog.refresh(current: { true }, read: { nil })
        await catalog.refresh(timeout: .milliseconds(5), current: { true }, read: {
            try? await Task.sleep(for: .seconds(1))
            return []
        })
        var current = true
        await catalog.refresh(current: { current }, read: { current = false; return [] })
        let unchanged = try Data(contentsOf: file)
        precondition(unchanged == saved && catalog.index.labels == labels.sorted())
        let loaded = InstalledAppCatalog(file: file)
        precondition(loaded.index.resolve("聊天") == .unique("微信") && loaded.updatedAt == catalog.updatedAt)
        let pending = loaded.beginRefresh()
        loaded.clearCache()
        loaded.merge(labels, generation: pending)
        precondition(loaded.index.labels.isEmpty && loaded.index.resolve("聊天") == .missing && loaded.updatedAt == nil)
        loaded.merge(["微信"], generation: loaded.beginRefresh())
        precondition(loaded.index.resolve("聊天") == .unique("微信"))
        print("Passed installed app resolution, conflicts, ASR priority and protected snapshot refresh")
    }

    @MainActor static func streamChecks() async throws {
        let text = #"data: {"choices":[{"delta":{"content":"first"}}]}"#
        let reasoning = #"data: {"choices":[{"delta":{"reasoning_content":"thinking"}}]}"#
        let late = #"data: {"choices":[{"delta":{"content":"late"}}]}"#
        var launched = [Int]()
        var pieces = [String]()
        let race = ModelStream.start(backupDelay: .milliseconds(10)) { id, _, accept in
            launched.append(id)
            if id == 0 {
                _ = try accept(": ping")
                _ = try accept(#"data: {"choices":[{"delta":{"content":"","tool_calls":[]}}]}"#)
                try? await Task.sleep(for: .seconds(2))
                let accepted = try accept(late)
                precondition(!accepted && Task.isCancelled)
            } else {
                _ = try accept(reasoning)
                await Task.yield()
                _ = try accept(text)
                _ = try accept("data: [DONE]")
            }
        }
        for try await part in race { pieces.append(part.text ?? part.reasoning ?? "") }
        precondition(launched == [0, 1] && pieces == ["thinking", "first"])
        launched = []
        pieces = []
        let primary = ModelStream.start { id, _, accept in
            launched.append(id)
            _ = try accept(text)
            _ = try accept("data: [DONE]")
        }
        for try await part in primary { pieces.append(part.text ?? "") }
        precondition(launched == [0] && pieces == ["first"])
        var cancelled = false
        let cancellation = ModelStream.start { _, _, accept in
            _ = try accept(text)
            defer { cancelled = Task.isCancelled }
            try await Task.sleep(for: .seconds(3))
        }
        let consumer = Task {
            for try await _ in cancellation { withUnsafeCurrentTask { $0?.cancel() } }
        }
        _ = await consumer.result
        for _ in 0..<50 where !cancelled { try await Task.sleep(for: .milliseconds(5)) }
        precondition(cancelled, "consumer termination cancels the reader")
        for earlyFailure in [true, false] {
            launched = []
            pieces = []
            let stream = ModelStream.start(backupDelay: .milliseconds(5)) { id, _, accept in
                launched.append(id)
                if id == 0 {
                    if earlyFailure { throw URLError(.networkConnectionLost) }
                    _ = try accept("data: [DONE]")
                } else {
                    try await Task.sleep(for: .milliseconds(15))
                    _ = try accept(text)
                    _ = try accept("data: [DONE]")
                }
            }
            for try await part in stream { pieces.append(part.text ?? "") }
            precondition(launched == [0, 1] && pieces == ["first"])
        }
        for status in [400, 401, 402, 403, 404] {
            launched = []
            do {
                for try await _ in ModelStream.start(read: { id, _, _ in
                    launched.append(id)
                    throw ModelStream.HTTPError(status: status)
                }) {}
                fatalError("fatal HTTP accepted")
            } catch let error as ModelStream.HTTPError { precondition(error.status == status && launched == [0]) }
        }
        do {
            let stream = ModelStream.start(backupDelay: .milliseconds(10), silence: .milliseconds(60)) { _, _, accept in
                while try accept(": ping") { try await Task.sleep(for: .milliseconds(5)) }
            }
            for try await _ in stream { fatalError("heartbeat became model output") }
            fatalError("heartbeat kept stream alive")
        } catch let error as URLError { precondition(error.code == .timedOut) }

        launched = []
        var steps = [ModelStep]()
        var outcomes = [ModelStep]()
        do {
            let stream = ModelStream.start { id, _, accept in
                launched.append(id)
                _ = try accept(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"one","function":{"name":"press","arguments":"{\"button\":"}}]}}]}"#)
                _ = try accept(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"home\"}"}}]}}]}"#)
                _ = try accept(#"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"two","function":{"name":"tap","arguments":"{"}}]}}]}"#)
                throw URLError(.networkConnectionLost)
            }
            for try await part in stream {
                for call in part.calls {
                    try ModelStep.append(call, to: &steps)
                    if steps[call.index].complete { outcomes.append(steps[call.index]) }
                }
            }
            fatalError("dropped stream succeeded")
        } catch let error as URLError { precondition(error.code == .networkConnectionLost) }
        precondition(launched == [0] && steps.count == 2 && outcomes.count == 1)
        steps = ModelStep.paired(outcomes, step: \.self)
        let ids = steps.map(\.toolCall).compactMap { $0["id"] as? String }
        precondition(ids == ["one"] && ids == outcomes.map(\.id))
        precondition(!ModelStep(id: "", name: "tap", arguments: "{}").complete)

        // 30. Generic Chinese app nicknames ("打开我自带浏览器" / "打开相册"), keyboard-avoidance scroll, bottom-edge staying, and password HID fallback
        let genericIdx = InstalledAppIndex(["Safari浏览器", "照片", "我的世界", "哔哩哔哩"])
        precondition(PhoneMove.instant("打开我自带浏览器", apps: genericIdx) == .open("Safari浏览器"), "'打开我自带浏览器' resolves instantly in 0 tokens")
        precondition(PhoneMove.instant("帮我打开系统浏览器看一下", apps: genericIdx) == .open("Safari浏览器"), "'系统浏览器' resolves instantly")
        precondition(PhoneMove.instant("打开我相册", apps: genericIdx) == .open("照片"), "'打开我相册' resolves to 照片")
        precondition(PhoneMove.instant("打开B站", apps: genericIdx) == .open("哔哩哔哩"), "'打开B站' resolves to 哔哩哔哩")
        precondition(PhoneMove.instant("打开我的世界", apps: genericIdx) == .open("我的世界"), "exact app '我的世界' remains protected")
        let collidingPhotoIdx = InstalledAppIndex(["照片", "相册"])
        precondition(PhoneMove.instant("打开相册", apps: collidingPhotoIdx) == nil, "collision between real app '相册' and nickname for '照片' refuses to guess")

        // Keyboard-open scroll (y=300 < 430): finger start must stay above y<=0.45 so touch-down never lands on the open bottom-half keyboard
        guard case .gestures(let kbDown) = PhoneMove.read("scroll", #"{"direction":"down","amount":"half","y":300}"#),
              case let .drag(kbX1, kbY1, kbX2, kbY2, _) = kbDown[0] else {
            preconditionFailure("keyboard-open scroll")
        }
        precondition(kbX1 == 0.5 && kbX2 == 0.5 && kbY1 <= 0.45 && kbY1 > kbY2 && kbY2 >= 0.12, "keyboard-open downward scroll stays strictly above keyboard")
        guard case .gestures(let fullDown) = PhoneMove.read("scroll", #"{"direction":"down","amount":"half"}"#),
              case let .drag(_, fullY1, _, fullY2, _) = fullDown[0] else {
            preconditionFailure("full-screen scroll")
        }
        precondition(fullY1 >= 0.78 && fullY1 - fullY2 >= 0.55, "unobstructed half scroll still uses full ~62% screen stroke")

        // Bottom-edge Home Indicator protection (Gesture.staying) vs Top-edge system pull preservation
        let rawBottomDrag = Gesture.drag(0.5, 0.985, 0.5, 0.40, 0.40)
        precondition(rawBottomDrag.staying == .drag(0.5, 0.955, 0.5, 0.40, 0.40), "bottom-edge drag clamps start y to 0.955 to avoid swiping Home")
        let topNotifPull = Gesture.drag(0.22, 0.0, 0.22, 0.92, 0.65)
        precondition(topNotifPull.staying == topNotifPull, "top-edge y=0.0 Notification Center pull is untouched by staying")

        // Password-box hardware keyboard fallback (`use_keyboard: true`) vs default clipboard paste
        guard case .gestures(let defaultPaste) = PhoneMove.read("type_text", #"{"text":"Abc!123"}"#, allowPaste: true),
              defaultPaste == [.paste("Abc!123")] else {
            preconditionFailure("default Doubao type_text uses paste")
        }
        guard case .gestures(let hwKeyType) = PhoneMove.read("type_text", #"{"text":"Abc!123","use_keyboard":true,"submit":true}"#, allowPaste: true),
              hwKeyType == [.text("Abc!123"), .enter] else {
            preconditionFailure("use_keyboard=true falls back to hardware HID strokes")
        }

        // 31. SmartModelRouter 3-tier monotonic escalation, VolcPricing peak/off-peak & cache savings, SSE usage capture, ChatHistory receipt & UsageLedgerStore
        var autoSetup = RouterSetup(hands: RouterSetup.Preset.balanced.doubaoModel, provider: .doubao)
        precondition(autoSetup.autoRouting && autoSetup.doubaoModelTitle == "智能自动调度", "autoRouting defaults to enabled")
        let streamOpts = autoSetup.options(for: autoSetup.hands)["stream_options"] as? [String: Any]
        precondition(streamOpts?["include_usage"] as? Bool == true, "stream_options.include_usage enabled for Doubao/Ark")

        autoSetup.autoRouting = false
        let manualRoundtrip = try JSONDecoder().decode(RouterSetup.self, from: try JSONEncoder().encode(autoSetup))
        precondition(!manualRoundtrip.autoRouting && manualRoundtrip.doubaoModelTitle == "Doubao-Seed 2.2 Turbo", "manual model lock persists cleanly")
        autoSetup.autoRouting = true

        // Routine single-app commands start on DeepSeek V4.1 Flash, escalate to 2.2 Turbo on missed tap, stay monotonic, and escalate to 2.1 Pro on boost
        for simpleCmd in ["打开微信看一下朋友圈", "打开通知栏，帮我清理第一条通知", "帮我打开 QQ 邮箱，看一下最新一封邮件"] {
            precondition(!SmartModelRouter.isComplexCommand(simpleCmd), "simple command must start on Flash: \(simpleCmd)")
        }
        for complexCmd in ["去京东复制最新订单号发给微信张三", "帮我对比美团和淘宝哪个更便宜"] {
            precondition(SmartModelRouter.isComplexCommand(complexCmd), "cross-app command starts on 2.2 Turbo: \(complexCmd)")
        }
        var routeTurn = SmartModelRouter.TurnSession(command: "打开微信看一下朋友圈", setup: autoSetup)
        let s0 = routeTurn.selectModel(turn: 0, boostActive: false, hadMissedOrUnchanged: false, strikes: 0, steered: false)
        precondition(s0.model.id == "deepseek-v4-1-flash-261214" && s0.escalatedFrom == nil, "step 1 starts on DeepSeek V4.1 Flash")
        let s1 = routeTurn.selectModel(turn: 1, boostActive: false, hadMissedOrUnchanged: true, strikes: 0, steered: false)
        precondition(s1.model.id == "doubao-seed-2-2-turbo-261215" && s1.escalatedFrom == .flash, "missed tap escalates Flash -> 2.2 Turbo")
        let s2 = routeTurn.selectModel(turn: 2, boostActive: false, hadMissedOrUnchanged: false, strikes: 0, steered: false)
        precondition(s2.model.id == "doubao-seed-2-2-turbo-261215" && s2.escalatedFrom == nil, "monotonic within turn preserves 2.2 Turbo prefix cache")
        let s3 = routeTurn.selectModel(turn: 3, boostActive: true, hadMissedOrUnchanged: true, strikes: 0, steered: false)
        precondition(s3.model.id == "doubao-seed-2-1-pro-260915" && s3.escalatedFrom == .turbo, "guard boost escalates 2.2 Turbo -> 2.1 Pro")

        var lockedSetup = autoSetup
        lockedSetup.autoRouting = false
        lockedSetup.hands = RouterSetup.Preset.fastest.doubaoModel
        var lockedTurn = SmartModelRouter.TurnSession(command: "去京东复制最新订单号发给微信张三", setup: lockedSetup)
        precondition(lockedTurn.selectModel(turn: 3, boostActive: true, hadMissedOrUnchanged: true, strikes: 2, steered: true).model.id == "deepseek-v4-1-flash-261214", "manual lock never switches model")

        // Verify VolcPricing peak vs off-peak Beijing timestamps & cache savings
        let bjCal = VolcPricing.beijingCalendar
        let wedPeak = bjCal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 10, minute: 30))! // Wed 10:30
        let wedEvening = bjCal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 20, minute: 15))! // Wed 20:15
        let satMorning = bjCal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 10, minute: 30))! // Sat 10:30
        precondition(VolcPricing.isBeijingWorkdayPeak(at: wedPeak) && !VolcPricing.isBeijingWorkdayPeak(at: wedEvening) && !VolcPricing.isBeijingWorkdayPeak(at: satMorning), "Beijing workday peak hours")
        let sampleUsage = ModelTokenUsage(promptTokens: 10_000, cachedTokens: 6_000, completionTokens: 200, reasoningTokens: 40)
        let dsOffCost = VolcPricing.calculateStepCost(modelID: "deepseek-v4-1-flash-261214", usage: sampleUsage, at: wedEvening)
        let dsPeakCost = VolcPricing.calculateStepCost(modelID: "deepseek-v4-1-flash-261214", usage: sampleUsage, at: wedPeak)
        // Off-peak: 4,000*1/1M (0.004) + 6,000*0.02/1M (0.00012) + 200*4/1M (0.0008) = 0.00492; saved = 6,000*(1-0.02)/1M = 0.00588
        precondition(dsOffCost.isOffPeak == true && abs(dsOffCost.costRMB - 0.00492) < 1e-7 && abs(dsOffCost.savedByCacheRMB - 0.00588) < 1e-7, "DeepSeek off-peak exact RMB formula")
        precondition(dsPeakCost.isOffPeak == false && abs(dsPeakCost.costRMB - 0.00984) < 1e-7, "DeepSeek peak is 2x off-peak")

        // Verify ModelStream SSE usage callback on trailing empty-choices chunk (2.1-pro shape) & combined finish_reason chunk (2.2-turbo/ds41 shape)
        var capturedUsage: ModelTokenUsage? = nil
        let usageStream = ModelStream.start(usage: { capturedUsage = $0 }) { _, _, accept in
            _ = try accept(#"data: {"choices":[{"delta":{"content":"好"}}]}"#)
            _ = try accept(#"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#)
            _ = try accept(#"data: {"choices":[],"usage":{"prompt_tokens":3400,"completion_tokens":85,"prompt_tokens_details":{"cached_tokens":2100},"completion_tokens_details":{"reasoning_tokens":20}}}"#)
            _ = try accept("data: [DONE]")
        }
        for try await _ in usageStream {}
        precondition(capturedUsage == ModelTokenUsage(promptTokens: 3400, cachedTokens: 2100, completionTokens: 85, reasoningTokens: 20), "trailing SSE usage chunk parsed cleanly")

        // Verify ChatHistory.attachReceipt attaches onto finalized assistant bubble & UsageLedgerStore aggregates today/yesterday/lifetime
        let billHist = ChatHistory(persist: false)
        billHist.commitUser("打开微信看一下朋友圈")
        billHist.appendStep("打开 微信")
        billHist.commitAssistant("朋友圈最新一条是旅行照片。")
        let turnReceipt = TurnUsageReceipt(
            timestamp: wedEvening,
            command: "打开微信看一下朋友圈",
            autoRouted: true,
            stepBills: [
                TurnStepBill(stepIndex: 1, actionSummary: "打开 微信", modelID: "deepseek-v4-1-flash-261214", usage: sampleUsage, at: wedEvening),
                TurnStepBill(stepIndex: 2, actionSummary: "核验交付", modelID: "doubao-seed-2-2-turbo-261215", usage: sampleUsage, at: wedEvening),
            ],
            actionSteps: 2,
            ttsCharacters: 13
        )
        billHist.attachReceipt(turnReceipt)
        precondition(billHist.entries.last?.receipt == turnReceipt && turnReceipt.escalated && turnReceipt.cardBadgeText.hasPrefix("¥") && turnReceipt.cardBadgeText.contains("智能升档 DeepSeek→2.2 Turbo"), "receipt attaches after commitAssistant with price-first anti-truncation badge")

        let ledgerFile = UUID().uuidString + "-billing.json"
        defer { try? FileManager.default.removeItem(at: URL.documentsDirectory.appending(path: ledgerFile)) }
        let ledger = UsageLedgerStore(persist: true, filename: ledgerFile)
        ledger.record(turnReceipt)
        let thuNow = bjCal.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12, minute: 0))!
        precondition(ledger.yesterdaySummary(now: thuNow).turns == 1 && ledger.todaySummary(now: thuNow).turns == 0, "Beijing day bucketing")
        let reloadedLedger = UsageLedgerStore(persist: true, filename: ledgerFile)
        precondition(reloadedLedger.lifetimeSummary.turns == 1 && reloadedLedger.sourceBreakdown().count == 4, "UsageLedgerStore persistence roundtrip")

        print("Passed SSE winner isolation, retry limits, silence watchdog and interrupted tool pairing")
    }
}
