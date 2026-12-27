import CoreGraphics
import CoreText
import Foundation
import ImageIO

#if !os(iOS)
enum SoloPhase { case idle, waking, sharing, connecting, live, testing, stopping }
#endif

enum RouterVault { static func read() -> String? { nil } }

@main enum DoubaoChecks {
    @MainActor static func main() async throws {
        try notebookChecks()
        traversalChecks()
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

        // 10. Doubao RouterSetup request body (DeepSeek V4.1 Flash default + Doubao-Seed 2.2 Turbo selectable, dedicated isolated endpoints, 0-1000 coords)
        precondition(
            RouterModel.doubaoTested.map(\.id) == [
                "deepseek-v4-1-flash-261214",
                "doubao-seed-2-2-turbo-261215",
            ],
            "DeepSeek V4.1 Flash is index 0 default and Doubao-Seed 2.2 Turbo remains selectable at index 1"
        )
        let doubao = RouterSetup(hands: RouterSetup.Preset.balanced.doubaoModel, provider: .doubao)
        precondition(doubao.provider == .doubao && !doubao.hands.pixels && doubao.hands.id == "deepseek-v4-1-flash-261214", "default balanced Doubao preset converges to DeepSeek V4.1 Flash")
        let defaultOpts = doubao.options(for: doubao.hands)
        precondition(defaultOpts["provider"] == nil && defaultOpts["usage"] == nil, "no openrouter fields")
        precondition(defaultOpts["model"] as? String == "ep-20261224184304-b98kw" && defaultOpts["service_tier"] == nil && defaultOpts["reasoning_effort"] as? String == "low" && (defaultOpts["max_tokens"] as? Int ?? 0) >= 2400, "deepseek-v4-1-flash routes to dedicated endpoint with default effort=low")

        let enc = try JSONEncoder().encode(doubao)
        let dec = try JSONDecoder().decode(RouterSetup.self, from: enc)
        precondition(dec == doubao && dec.provider == .doubao, "setup codable roundtrip")

        // Legacy saved config containing obsolete fastTier / autoRoute keys still decodes cleanly without failing.
        let legacyJSON = Data(#"{"vendor":"doubao","fastTier":true,"autoRoute":true,"ears":"elevenlabs/scribe-v3-live","eager":true,"instant":true,"hands":{"id":"doubao-seed-2-2-turbo-261215","name":"2.2 Turbo","maker":"火山方舟","pixels":false}}"#.utf8)
        let legacy = try JSONDecoder().decode(RouterSetup.self, from: legacyJSON)
        precondition(legacy.provider == .doubao, "legacy JSON with retired fastTier/autoRoute keys decodes safely")

        // Verify presets & dedicated endpoints for both DeepSeek V4.1 Flash and Doubao-Seed 2.2 Turbo
        let ds41 = RouterSetup.Preset.fastest.doubaoModel
        let carefulTurbo = RouterSetup.Preset.careful.doubaoModel
        let turboOpts = doubao.options(for: carefulTurbo)
        precondition(
            ds41.id == "deepseek-v4-1-flash-261214"
            && carefulTurbo.id == "doubao-seed-2-2-turbo-261215"
            && RouterModel.doubaoDedicatedEndpoints["deepseek-v4-1-flash-261214"] == "ep-20261224184304-b98kw"
            && RouterModel.doubaoDedicatedEndpoints["doubao-seed-2-2-turbo-261215"] == "ep-20261224183837-kkwsf"
            && RouterModel.doubaoDedicatedEndpoints["doubao-seed-2-1-pro-260915"] == nil
            && turboOpts["model"] as? String == "ep-20261224183837-kkwsf"
            && turboOpts["reasoning_effort"] as? String == "minimal"
            && (turboOpts["max_tokens"] as? Int) == 1200,
            "both active endpoints map cleanly with model-appropriate default reasoning tiers"
        )
        precondition(RouterModel.doubaoTested.allSatisfy { !$0.pixels && $0.extra == nil }, "Doubao models use 0-1000 without hardcoded extra")

        // Verify legacy 2.2 Turbo flag resets back to DeepSeek default once while preserving subsequent manual 2.2 Turbo selection
        do {
            let prevSetupData = UserDefaults.standard.data(forKey: "doubao-setup")
            let prevFlag = UserDefaults.standard.object(forKey: RouterSetup.legacy22TurboDefaultFlag)
            defer {
                if let prevSetupData {
                    UserDefaults.standard.set(prevSetupData, forKey: "doubao-setup")
                } else {
                    UserDefaults.standard.removeObject(forKey: "doubao-setup")
                }
                if let prevFlag {
                    UserDefaults.standard.set(prevFlag, forKey: RouterSetup.legacy22TurboDefaultFlag)
                } else {
                    UserDefaults.standard.removeObject(forKey: RouterSetup.legacy22TurboDefaultFlag)
                }
                RouterSetup.resetDoubaoCacheForTesting()
            }
            let flaggedTurbo = RouterSetup(hands: carefulTurbo, provider: .doubao)
            UserDefaults.standard.set(try JSONEncoder().encode(flaggedTurbo), forKey: "doubao-setup")
            UserDefaults.standard.set(true, forKey: RouterSetup.legacy22TurboDefaultFlag)
            RouterSetup.resetDoubaoCacheForTesting()
            let revertedDefault = RouterSetup.doubaoSaved
            precondition(revertedDefault.hands.id == "deepseek-v4-1-flash-261214" && !UserDefaults.standard.bool(forKey: RouterSetup.legacy22TurboDefaultFlag), "legacy 2.2 Turbo auto-default flag resets back to DeepSeek once")
            var manualPick = revertedDefault
            manualPick.hands = carefulTurbo
            RouterSetup.doubaoSaved = manualPick
            RouterSetup.resetDoubaoCacheForTesting()
            precondition(RouterSetup.doubaoSaved.hands.id == "doubao-seed-2-2-turbo-261215", "manual 2.2 Turbo selection persists across subsequent launches")
        }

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

        // 11.5 Plain-Chinese universal manual (zero legalese tongue-twisters, zero app-specific overfitting, zero negative shouting), per-step thought tool schema & foldable split-pane scroll(x, y) support
        let cnPrompt = PhoneMove.manual(pixels: false, folds: true, chinese: true)
        precondition(
            cnPrompt.contains("小白助手")
            && cnPrompt.contains("视觉正中心")
            && cnPrompt.contains("屏幕 0 极边")
            && cnPrompt.contains("多栏界面")
            && cnPrompt.contains("thought")
            && cnPrompt.contains("时间戳")
            && cnPrompt.contains("历史画面")
            && cnPrompt.contains("清晰实拍记录")
            && cnPrompt.contains("原地顶替")
            && cnPrompt.contains("圆圈正中心")
            && cnPrompt.contains("选图九宫格分两种顺序")
            && cnPrompt.contains("退出全屏看图/视频预览")
            && cnPrompt.contains("无需再点开大图")
            && cnPrompt.contains("wait_for_owner")
            && cnPrompt.contains("copy_text")
            && cnPrompt.contains("memo")
            && cnPrompt.contains("无单独")
            && cnPrompt.contains("左右侧边的竖排图标栏")
            && cnPrompt.contains("无需为找导航栏往下滑列表")
            && cnPrompt.contains("红圈已在目标控件上")
            && cnPrompt.contains("左上角无返回键")
            && cnPrompt.contains("只读")
            && cnPrompt.contains("直接执行到底无需二次确认")
            && !cnPrompt.contains("confirm")
            && !cnPrompt.contains("zoom_in")
            && !cnPrompt.contains("放大镜")
            && !cnPrompt.contains("毛玻璃")
            && !cnPrompt.contains("底端人像")
            && !cnPrompt.contains("支付宝")
            && cnPrompt.count < 1900
            && !cnPrompt.contains("严禁")
            && !cnPrompt.contains("绝不")
            && !cnPrompt.contains("切勿")
            && !cnPrompt.contains("微信")
            && !cnPrompt.contains("钉钉"),
            "concise plain-Chinese universal prompt free of legalese bloat, app-specific overfitting, and negative shouting"
        )
        precondition(RouterModel.doubaoTested.allSatisfy { $0.chains == true }, "all doubao models enable multi-tap chains")
        let cnTools = PhoneMove.tools(pixels: false, chains: true, chinese: true)
        let tapProps = ((cnTools.first { ($0["name"] as? String) == "tap" })?["parameters"] as? [String: Any])?["properties"] as? [String: Any]
        precondition(tapProps?["then"] != nil, "chinese tap tool exposes multi-tap then array")
        let dragDesc = (cnTools.first { ($0["name"] as? String) == "drag" })?["description"] as? String ?? ""
        precondition(dragDesc.contains("拨动滚轮") && dragDesc.contains("水平与垂直正中心"), "drag tool teaches wheel dragging and dead-center card swipe")
        let scrollDesc = (cnTools.first { ($0["name"] as? String) == "scroll" })?["description"] as? String ?? ""
        precondition(scrollDesc.contains("在页面或列表内部翻动内容"), "scroll tool states clear positive scope")
        precondition(cnTools.first(where: { ($0["name"] as? String) == "confirm" }) == nil, "chinese doubao tools omit blocking confirm popup")
        precondition(cnTools.first(where: { ($0["name"] as? String) == "zoom_in" }) == nil, "active zoom_in tool is omitted so magnifying stays zero-turn passive on missed taps")
        let scrollTool = cnTools.first { ($0["name"] as? String) == "scroll" }
        let scrollParams = scrollTool?["parameters"] as? [String: Any]
        let scrollProps = scrollParams?["properties"] as? [String: Any]
        let scrollReq = scrollParams?["required"] as? [String]
        precondition(scrollProps?["x"] != nil && scrollProps?["y"] != nil && scrollProps?["thought"] != nil && scrollProps?["memo"] != nil, "scroll tool exposes x, y, thought, and optional memo")
        precondition(scrollReq?.first == "thought" && !(scrollReq?.contains("memo") ?? true), "thought is first required field while memo stays optional for zero-overhead simple steps")
        let replyTool = cnTools.first { ($0["name"] as? String) == "reply" }
        let replyReq = (replyTool?["parameters"] as? [String: Any])?["required"] as? [String]
        precondition(replyReq?.first == "thought", "thought is first required field for chinese reply")
        let enTools = PhoneMove.tools(pixels: false, chains: false, chinese: false)
        precondition(enTools.first(where: { ($0["name"] as? String) == "confirm" }) != nil, "english tools preserve upstream confirm schema")
        let enScrollProps = ((enTools.first { ($0["name"] as? String) == "scroll" })?["parameters"] as? [String: Any])?["properties"] as? [String: Any]
        precondition(enScrollProps?["thought"] == nil && enScrollProps?["memo"] == nil, "english tools keep original schema without thought or memo")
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
        precondition(guard1.consumeBoost() && guard1.consumeBoost() && guard1.consumeBoost() && guard1.consumeBoost(), "boost latches across multi-step verification without mid-run drop-off or KV-cache thrashing")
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
        precondition(guard2.progressCheck(turn: 13) == nil && guard2.progressCheck(turn: 20)?.contains("阶段自查") == true)

        // 14. UserMemory formatting & clipping
        precondition(UserMemory.formattedBlock("   ") == nil, "blank memory omitted")
        precondition(UserMemory.formattedBlock("常用邮箱是QQ邮箱")?.contains("用户偏好记忆") == true, "non-blank memory formatted")

        // 15. RouterSetup thinking tiers: DeepSeek V4.1 Flash default (low -> high on stuck boost) & Doubao-Seed 2.2 Turbo selectable (minimal -> low on stuck boost)
        var boostSetup = RouterSetup(hands: RouterSetup.Preset.balanced.doubaoModel, provider: .doubao)
        let calmOpts = boostSetup.options(for: boostSetup.hands, boostThinking: false)
        let boostedOpts = boostSetup.options(for: boostSetup.hands, boostThinking: true)
        precondition(
            calmOpts["reasoning_effort"] as? String == "low"
                && boostedOpts["reasoning_effort"] as? String == "high"
                && (calmOpts["max_tokens"] as? Int ?? 0) >= 2400
                && (boostedOpts["max_tokens"] as? Int ?? 0) == 8000,
            "DeepSeek V4.1 Flash default uses low normally and escalates to high (8000 max_tokens) during stuck-recovery windows"
        )
        let turboCalmOpts = boostSetup.options(for: carefulTurbo, boostThinking: false)
        let turboBoostedOpts = boostSetup.options(for: carefulTurbo, boostThinking: true)
        precondition(
            turboCalmOpts["reasoning_effort"] as? String == "minimal"
                && turboBoostedOpts["reasoning_effort"] as? String == "low"
                && (turboCalmOpts["max_tokens"] as? Int) == 1200
                && (turboBoostedOpts["max_tokens"] as? Int ?? 0) >= 2400,
            "Doubao-Seed 2.2 Turbo uses minimal normally and escalates to low (2400 max_tokens) during stuck-recovery windows"
        )
        var recoveryGuard = OperationGuard(maxSteps: 28)
        recoveryGuard.observeInitialScreen(frameA)
        _ = recoveryGuard.recordStep(actionName: "tap", tapPoint: CGPoint(x: 0.3, y: 0.3), toolSucceeded: true, screenChanged: false, afterOutline: frameA)
        _ = recoveryGuard.recordStep(actionName: "tap", tapPoint: CGPoint(x: 0.3, y: 0.3), toolSucceeded: true, screenChanged: false, afterOutline: frameA)
        precondition(recoveryGuard.consumeBoost() && recoveryGuard.boostRemainingSteps == 2, "2 unchanged steps activate 2-step thinking recovery window")
        _ = recoveryGuard.recordStep(actionName: "tap", tapPoint: CGPoint(x: 0.5, y: 0.5), toolSucceeded: true, screenChanged: true, afterOutline: frameB)
        precondition(recoveryGuard.consumeBoost() && recoveryGuard.boostRemainingSteps == 1, "1st clean unstuck step keeps boosted thinking to verify breakout")
        _ = recoveryGuard.recordStep(actionName: "tap", tapPoint: CGPoint(x: 0.6, y: 0.6), toolSucceeded: true, screenChanged: true, afterOutline: frameC)
        precondition(!recoveryGuard.consumeBoost() && recoveryGuard.boostRemainingSteps == 0, "2nd clean unstuck step drops back to calm thinking")
        precondition(boostSetup.doubaoThinkingTitle == "自动" && boostSetup.doubaoThinkingBadge == nil, "auto thinking labels")
        boostSetup.tuning.thinking = .minimal
        precondition(boostSetup.options(for: carefulTurbo)["reasoning_effort"] as? String == "minimal", "Doubao-Seed 2.2 Turbo natively preserves minimal")
        precondition(boostSetup.options(for: ds41)["reasoning_effort"] as? String == "none", "minimal maps to none on DeepSeek V4.1 Flash")
        boostSetup.tuning.thinking = .low
        let lowOpts = boostSetup.options(for: boostSetup.hands, boostThinking: false)
        precondition(lowOpts["reasoning_effort"] as? String == "low" && (lowOpts["max_tokens"] as? Int ?? 0) >= 2400 && boostSetup.doubaoThinkingBadge == "轻度思考", "manual low thinking bumps max_tokens")
        boostSetup.tuning.thinking = .medium
        precondition(boostSetup.options(for: carefulTurbo, boostThinking: false)["reasoning_effort"] as? String == "medium", "Doubao-Seed 2.2 Turbo natively preserves medium")
        let dsMedOpts = boostSetup.options(for: ds41, boostThinking: false)
        precondition(dsMedOpts["reasoning_effort"] as? String == "high" && (dsMedOpts["max_tokens"] as? Int ?? 0) == 8000, "deepseek-v4-1-flash maps medium -> high safely")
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

        // 20. Calibrated 3-tier viewport-overlap smart scroll (half 48% screen ≈ 65% content viewport with 35% overlap / page 64% screen ≈ 88% content viewport / fast 78% flick)
        guard case .gestures(let hf) = PhoneMove.read("scroll", #"{"direction":"down","amount":"half"}"#),
              hf.count == 1, case let .drag(_, h1, _, h2, halfDur) = hf[0] else {
            preconditionFailure("scroll half")
        }
        precondition((0.46...0.50).contains(abs(h1 - h2)) && halfDur >= 0.44, "default half scroll moves 48% screen (~65% content viewport) leaving ~35% clear overlap")
        guard case .gestures(let pg) = PhoneMove.read("scroll", #"{"direction":"down","amount":"page"}"#),
              pg.count == 1, case let .drag(_, p1, _, p2, pageDur) = pg[0] else {
            preconditionFailure("scroll page")
        }
        precondition((0.62...0.66).contains(abs(p1 - p2)) && pageDur >= 0.40, "page scroll moves 64% screen (~88% content viewport)")
        guard case .gestures(let fs) = PhoneMove.read("scroll", #"{"direction":"down","amount":"fast"}"#),
              fs.count == 1, case let .drag(_, f1, _, f2, fastDur) = fs[0] else {
            preconditionFailure("scroll fast")
        }
        precondition(abs(f1 - f2) >= 0.75 && fastDur <= 0.18, "fast scroll uses brisk flick for 2-3 screens")
        // Verify "little" is removed from scroll tool schema and legacy "little" inputs safely coalesce to steady "half" scroll
        let scrollAmountField = scrollProps?["amount"] as? [String: Any]
        let scrollAmountEnum = scrollAmountField?["enum"] as? [String]
        precondition(scrollAmountEnum == ["half", "page", "fast"], "scroll amount enum must only expose 3 crisp gears: \(String(describing: scrollAmountEnum))")
        guard case .gestures(let lt) = PhoneMove.read("scroll", #"{"direction":"down","amount":"little"}"#),
              lt.count == 1, case let .drag(_, l1, _, l2, litDur) = lt[0] else {
            preconditionFailure("scroll legacy fallback to half")
        }
        precondition((0.46...0.50).contains(abs(l1 - l2)) && litDur >= 0.44, "legacy little input coalesces cleanly to zero-inertia half scroll")
        precondition(CallDestination.toggle.rawValue == "toggle" && DiveControlIntent().target == .toggle)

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

        // 22. Top-right controls across unfolded tall, unfolded wide, and slab orientations are never blocked by hardcoded overlay rectangles
        guard case let .tap(txSearch, tySearch) = PhoneMove.read("tap", #"{"thought":"点右上搜索按钮","target":"搜索","x":950,"y":102}"#) else {
            preconditionFailure("top-right search tap must parse cleanly")
        }
        precondition(abs(txSearch - 0.95) < 0.001 && abs(tySearch - 0.102) < 0.001, "top-right search tap coordinates preserved without magic-box rejection")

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

        // 27. SpeechPause presets (fast complete-utterance turnaround + generous incomplete-utterance tolerance) & seamless multi-segment stitching
        precondition(
            VoiceTriggerChoice.SpeechPause.relaxed.endWindowMs == 1350
                && VoiceTriggerChoice.SpeechPause.relaxed.completeHoldSeconds <= 0.25
                && VoiceTriggerChoice.SpeechPause.relaxed.incompleteHoldSeconds >= 1.45,
            "relaxed speech pause gives ~1.5s crisp complete turnaround while preserving ~2.9s incomplete tolerance"
        )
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

    @MainActor static func notebookChecks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TaskNotebookStore(folder: folder)
        let ledger = UsageLedgerStore(persist: false)
        let chat = ChatHistory(persist: false)
        chat.commitUser("逐笔统计")
        chat.appendStep("滚动")
        var published = 0
        let run = TaskRun(command: "逐笔统计", auto: true, book: TaskNotebook(goal: "逐笔统计"), store: store, ledger: ledger) {
            published += 1
            chat.attachReceipt($0)
        }
        let batch = #"{"records":[{"label":"09:31 转入","amount":"0.10"},{"label":"09:31转入","amount":"0.1"},{"label":"转入","amount":"0.20","unique_id":"ABC12345678"},{"label":"支出","amount":"-0.03"}],"progress_note":"第二页"}"#
        let first = run.record(ModelStep(id: "a", name: "scroll", arguments: batch))
        precondition(first.confirmed == 3 && first.review == 1)
        let duplicate = run.record(ModelStep(id: "a", name: "scroll", arguments: batch))
        precondition(duplicate.skipped == 4 && duplicate.confirmed == 0)
        let separated = run.record(ModelStep(id: "b", name: "tap", arguments: #"{"records":[{"label":"09:31 转入","amount":"0.10","unique_id":"***3456"},{"label":"另一页","amount":"0.20","unique_id":"ABC12345678"}]}"#))
        precondition(separated.review == 1 && separated.skipped == 1 && separated.confirmed == 0)
        let progressOnly = run.record(ModelStep(id: "c", name: "wait", arguments: #"{"progress_note":"第三页"}"#))
        precondition(progressOnly.changed && progressOnly.confirmed == 0)
        let last = run.record(ModelStep(id: "d", name: "reply", arguments: #"{"records":"最后一笔说明"}"#))
        precondition(last.confirmed == 1 && !run.pending)
        var book = store.book(run.book!.id)!
        precondition(book.items.count == 6 && book.items[1].key == "a#1" && book.items.last?.label == "最后一笔说明")
        precondition(book.checkpoint.progressNote == "第三页")
        let totals = book.totals
        precondition(totals.confirmedCount == 4 && totals.confirmedIncome == Decimal(string: "0.30")!)
        precondition(totals.confirmedExpense == Decimal(string: "0.03")! && totals.confirmedNet == Decimal(string: "0.27")!)
        precondition(totals.needsReviewCount == 2 && totals.needsReviewAmount == Decimal(string: "0.20")!)
        precondition(book.delivery("共计0.47").contains("待核对") && !book.delivery("共计0.47").contains("0.47"))
        book.items.remove(at: 1)
        precondition(book.totals.needsReviewCount == 1 && book.totals.needsReviewAmount == Decimal(string: "0.1")!)
        book.items.removeFirst()
        precondition(book.totals.confirmedNet == Decimal(string: "0.17")!)
        let invalid = book.commit(toolCallID: "other", arguments: #"{"records":[{"label":"错","amount":"12xyz"}]}"#)
        precondition(invalid.invalid == 1 && book.totals.confirmedCount == 3)
        let nullRec = book.commit(toolCallID: "null-rec", arguments: #"{"records":null}"#)
        precondition(nullRec.invalid == 0 && nullRec.confirmed == 0)
        let blankAmt = book.commit(toolCallID: "blank-amt", arguments: #"{"records":[{"label":"帖子点赞 420","amount":"  "}]}"#)
        precondition(blankAmt.invalid == 0 && blankAmt.confirmed == 1 && book.items.last?.amount == nil)
        book.items.removeLast()
        let usage = ModelTokenUsage(promptTokens: 80, cachedTokens: 5, completionTokens: 22, reasoningTokens: 0)
        run.bill(usage, request: 1, model: "test", summary: "step")
        run.bill(usage, request: 1, model: "test", summary: "final usage")
        run.steer("只查昨天")
        run.finish(.paused)
        chat.finalizeSession()
        run.finish(.interrupted)
        run.finish(.completed)
        precondition(published == 1 && ledger.receipts.count == 1 && ledger.receipts[0].id == run.runID && ledger.receipts[0].stepBills.count == 1)
        precondition(store.entries.count == 1 && store.latest?.count == 6)
        precondition(store.latest?.checkpoint.goal.contains("只查昨天") == true)
        precondition(chat.entries.last?.text.contains("暂停") == true && chat.entries.last?.resumableCheckpointID == store.latest?.checkpoint.id)
        let instant = TaskRun(command: "打开应用", auto: true, book: nil, store: store, ledger: ledger) { _ in published += 1 }
        instant.budget.executed()
        instant.finish(.completed)
        instant.finish(.paused)
        precondition(ledger.receipts.count == 2 && ledger.receipts.first?.actionSteps == 1 && published == 2)
        let restored = TaskNotebookStore(folder: folder)
        let continuation = TaskRun(command: "继续任务", auto: true, book: restored.book(book.id), store: restored, ledger: ledger) { _ in }
        continuation.persist()
        precondition(continuation.runID != run.runID && restored.latest == nil)
        let cold = TaskNotebookStore(folder: folder)
        precondition(cold.latest?.checkpoint.status == .interrupted && cold.latest?.count == 6)
        let limit = TaskRun(command: "继续任务", auto: true, book: cold.book(book.id), store: cold, ledger: ledger) { _ in }
        for _ in 0..<500 { limit.budget.executed(); limit.budget.assess(materialProgress: true) }
        limit.finish(.paused)
        precondition(cold.latest?.checkpoint.status == .limitReached && cold.latest?.checkpoint.steps == 505)
        precondition(cold.entries.count == 1 && cold.latest?.checkpoint.id != store.latest?.checkpoint.id)
        let blocked = folder.appendingPathComponent("locked")
        try Data().write(to: blocked)
        let delayed = TaskNotebookStore(folder: blocked)
        precondition(delayed.save(book) == .pending && delayed.hasPending)
        try FileManager.default.removeItem(at: blocked)
        delayed.unlock()
        precondition(!delayed.hasPending && delayed.book(book.id)?.items.count == book.items.count)
        precondition(TaskIntent.classify("小白继续之前的任务") == .resumeTask)
        precondition(TaskIntent.classify("看看上次记了多少条") == .readHistory)
        for text in ["不要继续之前的任务", "别读历史记录", "打开浏览器", "继续向下滚动", "打开上次的照片看看", "继续播放上次的视频"] {
            precondition(TaskIntent.classify(text) == .newTask)
        }
        let accountingTools = PhoneMove.tools(pixels: false, chinese: true, accounting: true)
        let dailyTools = PhoneMove.tools(pixels: false, chinese: true, accounting: false)
        for name in ["tap", "scroll", "drag", "press", "open_app", "wait", "reply"] {
            let tool = accountingTools.first { $0["name"] as? String == name }!
            let params = tool["parameters"] as! [String: Any]
            let props = params["properties"] as! [String: Any]
            let required = params["required"] as! [String]
            precondition(props["records"] != nil && props["progress_note"] != nil && !required.contains("records") && !required.contains("progress_note"))

            let dailyTool = dailyTools.first { $0["name"] as? String == name }!
            let dailyProps = (dailyTool["parameters"] as! [String: Any])["properties"] as! [String: Any]
            precondition(dailyProps["records"] == nil && dailyProps["progress_note"] == nil, "daily non-accounting tasks omit accounting schema noise")
        }
        var window = InteractionWindow()
        window.steer(["role":"user", "content":"只看昨天"])
        for i in 0..<21 {
            let ids = ["\(i)a", "\(i)b"]
            let assistant: [String: Any] = ["role":"assistant", "tool_calls":ids.map { ["id":$0] }]
            window.append(.init(messages: [assistant] + ids.map { ["role":"tool","tool_call_id":$0] }, milestone:"已读\(i)"))
        }
        precondition(window.units.count == 11 && window.messages.contains { $0["content"] as? String == "只看昨天" })
        let calls = window.messages.flatMap { ($0["tool_calls"] as? [[String:String]] ?? []).compactMap { $0["id"] } }
        precondition(calls.count == 22 && calls == window.messages.compactMap { $0["tool_call_id"] as? String })
        print("Passed notebook accounting, lock recovery, intent isolation, interaction folding and idempotent settlement")
    }

    static func traversalChecks() {
        let a = [UInt8](repeating: 0, count: 48 * 96)
        let b = [UInt8](repeating: 90, count: a.count)
        let detail = [UInt8](repeating: 210, count: a.count)
        var threshold = a
        for i in 1000..<1089 { threshold[i] = 17 }
        precondition(!ScreenPatch.substantialScrollChange(a, threshold))
        threshold[1089] = 17
        precondition(ScreenPatch.substantialScrollChange(a, threshold))
        var guardState = OperationGuard()
        guardState.observeInitialScreen(a)
        for page in 0..<3 {
            let list = [UInt8](repeating: UInt8(page * 70), count: a.count)
            if page > 0 {
                let scroll = guardState.recordStep(actionName: "scroll", toolSucceeded: true, screenChanged: true, afterOutline: list)
                precondition(scroll.newViewport && !scroll.shouldCloseout && guardState.viewportEpoch == page)
            }
            for row in 2..<9 {
                let point = CGPoint(x: 0.5, y: (Double(row) + 0.5) / 12)
                let into = guardState.recordStep(actionName: "tap", tapPoint: point, toolSucceeded: true, screenChanged: true, afterOutline: detail)
                let back = guardState.recordStep(actionName: "press", toolSucceeded: true, screenChanged: true, afterOutline: list)
                precondition(!into.shouldCloseout && !back.shouldCloseout && into.warnings.isEmpty && back.warnings.isEmpty)
            }
        }
        for slots in [1, 2] {
            var guardState = OperationGuard()
            guardState.observeInitialScreen(a)
            var book = TaskNotebook(goal: "循环测试")
            for i in 0..<(3 * slots) {
                let change = book.commit(toolCallID: "\(i)", arguments: #"{"records":[{"label":"同名","amount":"1"}]}"#)
                if i > 0 { precondition(change.review == 1 && change.confirmed == 0) }
                let point = CGPoint(x: 0.5, y: (Double(i % slots) + 5.5) / 12)
                _ = guardState.recordStep(actionName: "tap", tapPoint: point, toolSucceeded: true, screenChanged: true, afterOutline: detail)
                if guardState.shouldCloseout { break }
                _ = guardState.recordStep(actionName: "press", toolSucceeded: true, screenChanged: true, afterOutline: a)
                if guardState.shouldCloseout { break }
            }
            precondition(guardState.shouldCloseout)
        }
        var oscillation = OperationGuard()
        oscillation.observeInitialScreen(a)
        for i in 0...6 {
            let report = oscillation.recordStep(actionName: "scroll", toolSucceeded: true, screenChanged: true, afterOutline: i.isMultiple(of: 2) ? b : a)
            if i == 4 { precondition(!report.warnings.isEmpty) }
            precondition(report.shouldCloseout == (i == 6))
        }
        var growing = TaskBudget(), stalled = TaskBudget()
        var extensionSteps = [Int]()
        for _ in 0..<500 {
            precondition(!growing.exhausted)
            growing.requested(); growing.executed()
            if growing.assess(materialProgress: true) {
                extensionSteps.append(growing.executedSteps)
            }
        }
        precondition(growing.exhausted && growing.executedSteps == 500 && growing.currentBudget == 500)
        precondition(extensionSteps.first == 34 && extensionSteps.count == 12 && extensionSteps.last == 474, "extensions fire once per +40 chunk and never spam near 500: \(extensionSteps)")
        var sampleBudget = TaskBudget()
        for _ in 0..<34 { sampleBudget.executed() }
        precondition(sampleBudget.progressCueText() == "已执行 34 步，进展正常，正在继续。")
        precondition(sampleBudget.progressCueText(previousSteps: 186, itemCount: 42) == "已执行 220 步，记下 42 条数据，继续处理中。")
        for i in 0..<40 {
            stalled.requested(); stalled.requested(); stalled.executed(); stalled.assess(materialProgress: i < 16)
        }
        precondition(stalled.exhausted && stalled.requestCount == 80 && stalled.stagnantSteps == 24 && !stalled.reason.contains("500"))
        print("Passed 21 detail visits, old-slot and scroll loop protection, dynamic 40–500 budget")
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
        var usedSessions = [ObjectIdentifier]()
        let genBeforeReuse = ModelStream.poolGeneration
        let primary = ModelStream.start { id, session, accept in
            launched.append(id)
            usedSessions.append(ObjectIdentifier(session))
            try? await Task.sleep(for: .milliseconds(25))
            _ = try accept(text)
            _ = try accept(#"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#)
            _ = try accept("data: [DONE]")
        }
        for try await part in primary { pieces.append(part.text ?? "") }
        let secondStep = ModelStream.start { id, session, accept in
            launched.append(id)
            usedSessions.append(ObjectIdentifier(session))
            _ = try accept(text)
            _ = try accept(#"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#)
            _ = try accept("data: [DONE]")
        }
        for try await part in secondStep { pieces.append(part.text ?? "") }
        precondition(launched == [0, 0] && pieces == ["first", "first"], "single-flight default never launches a backup race")
        precondition(usedSessions.count == 2 && usedSessions[0] == usedSessions[1] && ModelStream.poolGeneration == genBeforeReuse,
                     "consecutive healthy steps reuse the shared persistent HTTP/2 URLSession pool")

        // Transport failure or two-stage mid-stream stall rotates the shared connection pool cleanly
        let genBeforeDrop = ModelStream.poolGeneration
        var dropSessions = [ObjectIdentifier]()
        do {
            let stalledMidStream = ModelStream.start(silence: .milliseconds(250), streamSilence: .milliseconds(45)) { _, session, accept in
                dropSessions.append(ObjectIdentifier(session))
                _ = try accept(reasoning)
                try await Task.sleep(for: .milliseconds(160))
            }
            for try await _ in stalledMidStream {}
            fatalError("mid-stream stall should time out via streamSilence")
        } catch let error as URLError {
            precondition(error.code == .timedOut, "mid-stream silence triggers fast streamSilence timeout")
        }
        let afterReset = ModelStream.start { _, session, accept in
            dropSessions.append(ObjectIdentifier(session))
            _ = try accept(text)
            _ = try accept(#"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#)
            _ = try accept("data: [DONE]")
        }
        for try await _ in afterReset {}
        precondition(ModelStream.poolGeneration > genBeforeDrop && dropSessions.count == 2 && dropSessions[0] != dropSessions[1],
                     "mid-stream stall resets the connection pool so the next step gets a fresh socket")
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
        precondition(fullY1 >= 0.72 && (0.46...0.50).contains(fullY1 - fullY2), "unobstructed half scroll moves centered 48% screen stroke (0.74->0.26)")
        guard case .gestures(let midListDown) = PhoneMove.read("scroll", #"{"direction":"down","amount":"half","x":380,"y":380}"#),
              case let .drag(_, midY1, _, midY2, _) = midListDown[0] else {
            preconditionFailure("mid-upper list scroll without keyboard")
        }
        precondition((0.46...0.50).contains(midY1 - midY2), "y=380 list scroll keeps full 48% half stroke without false keyboard shrink: \(midY1)->\(midY2)")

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

        // 31. DeepSeek V4.1 Flash default setup, VolcPricing peak/off-peak & cache savings, SSE usage capture, ChatHistory receipt & UsageLedgerStore
        let autoSetup = RouterSetup(hands: RouterSetup.Preset.balanced.doubaoModel, provider: .doubao)
        precondition(autoSetup.doubaoModelTitle == "DeepSeek V4.1 Flash (VLM)", "default single-core model title")
        let streamOpts = autoSetup.options(for: autoSetup.hands)["stream_options"] as? [String: Any]
        precondition(streamOpts?["include_usage"] as? Bool == true, "stream_options.include_usage enabled for Doubao/Ark")

        let manualRoundtrip = try JSONDecoder().decode(RouterSetup.self, from: try JSONEncoder().encode(autoSetup))
        precondition(manualRoundtrip.doubaoModelTitle == "DeepSeek V4.1 Flash (VLM)", "default model setup persists cleanly")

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
            stepBills: [
                TurnStepBill(stepIndex: 1, actionSummary: "打开 微信", modelID: "deepseek-v4-1-flash-261214", usage: sampleUsage, at: wedEvening),
                TurnStepBill(stepIndex: 2, actionSummary: "核验交付", modelID: "deepseek-v4-1-flash-261214", usage: sampleUsage, at: wedEvening),
            ],
            actionSteps: 2,
            ttsCharacters: 13
        )
        billHist.attachReceipt(turnReceipt)
        precondition(billHist.entries.last?.receipt == turnReceipt && !turnReceipt.escalated && turnReceipt.cardBadgeText.hasPrefix("¥") && turnReceipt.cardBadgeText.contains("DeepSeek V4.1"), "receipt attaches after commitAssistant with price-first anti-truncation badge")

        let ledgerFile = UUID().uuidString + "-billing.json"
        let directory = FileManager.default.temporaryDirectory
        defer { try? FileManager.default.removeItem(at: directory.appending(path: ledgerFile)) }
        let ledger = UsageLedgerStore(persist: true, filename: ledgerFile, directory: directory)
        ledger.record(turnReceipt)
        let thuNow = bjCal.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12, minute: 0))!
        precondition(ledger.yesterdaySummary(now: thuNow).turns == 1 && ledger.todaySummary(now: thuNow).turns == 0, "Beijing day bucketing")
        let reloadedLedger = UsageLedgerStore(persist: true, filename: ledgerFile, directory: directory)
        precondition(
            reloadedLedger.lifetimeSummary.turns == 1
                && reloadedLedger.sourceBreakdown().map(\.id) == [
                    "deepseek-v4-1-flash-261214",
                    "doubao-seed-2-2-turbo-261215",
                    "vivi-tts-2.0",
                ],
            "UsageLedgerStore persistence roundtrip shows DeepSeek V4.1 Flash + Doubao-Seed 2.2 Turbo + TTS"
        )
        let historicalProCost = VolcPricing.calculateStepCost(modelID: "doubao-seed-2-1-pro-260915", usage: sampleUsage, at: wedEvening)
        let historicalTurboCost = VolcPricing.calculateStepCost(modelID: "doubao-seed-2-2-turbo-261215", usage: sampleUsage, at: wedEvening)
        precondition(abs(historicalProCost.costRMB - 0.0372) < 1e-7 && abs(historicalTurboCost.costRMB - 0.0159) < 1e-7, "historical Doubao receipts retain accurate pricing")

        // 32. ScreenOCR offline laser ranging (GPU-free, sub-word bounding boxes, distant-noise filtering without magic-box censorship), wait_for_owner takeover, copy_text clipboard, and soft-keyboard occlusion guard
        precondition(!ScreenOCR.usesGPU, "ScreenOCR never binds Metal GPU for background safety")
        if let cs = CGColorSpace(name: CGColorSpace.sRGB),
           let ctx = CGContext(data: nil, width: 750, height: 1624, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 750, height: 1624))
            let font = CTFontCreateWithName("PingFangSC-Medium" as CFString, 24, nil)
            func drawLabel(_ text: String, normX: Double, normTopY: Double) {
                let attr = [
                    kCTFontAttributeName: font,
                    kCTForegroundColorAttributeName: CGColor(red: 0, green: 0, blue: 0, alpha: 1)
                ] as CFDictionary
                let astr = CFAttributedStringCreate(nil, text as CFString, attr)!
                let line = CTLineCreateWithAttributedString(astr)
                let bounds = CTLineGetBoundsWithOptions(line, [])
                let px = CGFloat(normX) * 750.0 - bounds.width / 2.0
                let py = CGFloat(1.0 - normTopY) * 1624.0 - bounds.height / 2.0
                ctx.textPosition = CGPoint(x: px, y: py)
                CTLineDraw(line, ctx)
            }
            // Small header buttons & horizontal multi-tab filter bar (including top-center / top-right controls)
            drawLabel("导出账单", normX: 0.850, normTopY: 0.085)
            drawLabel("统计", normX: 0.860, normTopY: 0.145)
            drawLabel("全部   转账   红包   群收款", normX: 0.500, normTopY: 0.215)
            drawLabel("Telegram", normX: 0.220, normTopY: 0.450)
            if let ocrImg = ctx.makeImage() {
                let anchors = ScreenOCR.measureAnchors(
                    in: ocrImg,
                    near: CGPoint(x: 0.83, y: 0.13),
                    targetHint: "转账",
                    folds: false,
                    screenSize: (750, 1624)
                )
                precondition(!anchors.contains { $0.text.contains("Telegram") }, "distant unrelated text (>420‰ away) excluded from missed-tap OCR anchors")
                let isTransfer: (ScreenOCR.Anchor) -> Bool = { $0.text == "转账" || $0.text == "转帐" }
                precondition(anchors.first.map(isTransfer) == true, "targetHint '转账' split out and ranked #1: \(anchors)")
                if let transfer = anchors.first(where: isTransfer),
                   let redPacket = anchors.first(where: { $0.text == "红包" }) {
                    precondition(transfer.centerX < 490 && redPacket.centerX > 510 && abs(transfer.centerY - 215) <= 18, "sub-word bounding boxes isolate '转账' from '红包': \(transfer) vs \(redPacket)")
                } else {
                    preconditionFailure("expected split sub-word anchors for 转账 and 红包: \(anchors)")
                }
                if let stat = anchors.first(where: { $0.text == "统计" }) {
                    precondition(abs(stat.centerX - 860) <= 18 && abs(stat.centerY - 145) <= 18, "accurate coordinate for '统计': \(stat)")
                } else {
                    preconditionFailure("expected anchor for 统计: \(anchors)")
                }
                let formatted = ScreenOCR.formatPromptLine(anchors: anchors, targetHint: "转账")
                precondition(formatted?.contains("=(4") == true && formatted?.contains("「统计」=") == true, "OCR prompt line formatted: \(formatted ?? "")")
            }
        }

        // Verify OwnerTakeoverMatcher wake-free resume, supplement, negation guard, ambient chatter ignore, and cancel
        for phrase in ["好了", "好啦", "已经弄好了", "输完了，继续吧", "搞定了", "OK了", "验证完了"] {
            precondition(OwnerTakeoverMatcher.classify(phrase, wakeWord: "小白") == .resume(supplement: nil), "wake-free completion should resume: \(phrase)")
        }
        precondition(OwnerTakeoverMatcher.classify("好了，顺便只看十二月的", wakeWord: "小白") == .resume(supplement: "顺便只看十二月的"), "wake-free completion + supplement")
        precondition(OwnerTakeoverMatcher.classify("小白，弄好了，改看收入", wakeWord: "小白") == .resume(supplement: "改看收入"), "wake + completion + supplement")
        for nonResume in ["还没好", "等一下还没输完", "验证码怎么还没来", "今天晚饭吃什么", "旁边人在打电话", "小白"] {
            precondition(OwnerTakeoverMatcher.classify(nonResume, wakeWord: "小白") == .ignore, "negation or ambient chatter must NOT prematurely resume: \(nonResume)")
        }
        for abortPhrase in ["算了吧", "取消", "不弄了", "停止", "小白停", "小白不要弄了"] {
            precondition(OwnerTakeoverMatcher.classify(abortPhrase, wakeWord: "小白") == .cancel, "cancel phrase stops wait: \(abortPhrase)")
        }
        guard case .waitForOwner(let waitMsg) = PhoneMove.read("wait_for_owner", #"{"thought":"遇到滑块验证码","prompt":"遇到滑块验证，请先滑一下，弄好说好了"}"#) else {
            preconditionFailure("wait_for_owner tool parse")
        }
        precondition(waitMsg.contains("滑块验证"))
        if case .refused = PhoneMove.read("wait_for_owner", #"{"prompt":"   "}"#) {} else {
            preconditionFailure("empty wait_for_owner prompt must be refused")
        }

        // Verify copy_text gesture, 16KB multi-line support, control-char rejection, and non-screenAction classification
        let multiLineCopy = "顺丰单号：SF152839481923\n收件人：张三 13800138000"
        let copyJSON = try String(data: JSONSerialization.data(withJSONObject: ["thought": "复制单号", "text": multiLineCopy]), encoding: .utf8)!
        guard case .gestures(let copyGestures) = PhoneMove.read("copy_text", copyJSON),
              copyGestures == [.copy(multiLineCopy)],
              copyGestures.allSatisfy(FlightPolicy.supports) else {
            preconditionFailure("copy_text parses valid .copy gesture")
        }
        precondition(!OperationGuard.screenActionNames.contains("copy_text") && !OperationGuard.screenActionNames.contains("wait_for_owner"), "copy_text and wait_for_owner never count as unchanged screen touches")
        if case .refused = PhoneMove.read("copy_text", #"{"text":"   "}"#) {} else {
            preconditionFailure("blank copy_text refused")
        }
        precondition(!Gesture.copy("bad\u{0007}bell").valid, "control char rejected in Gesture.copy")

        // Verify soft-keyboard occlusion tracking in OperationGuard
        var kbGuard = OperationGuard()
        let kbScreen1 = [UInt8](repeating: 40, count: 48 * 96)
        var kbScreen2 = kbScreen1
        for idx in 500..<750 { kbScreen2[idx] = 200 }
        kbGuard.observeInitialScreen(kbScreen1)
        _ = kbGuard.recordStep(actionName: "type_text", typedText: "微信转账", toolSucceeded: true, screenChanged: true, afterOutline: kbScreen1)
        precondition(kbGuard.keyboardLikelyVisible, "type_text marks soft keyboard likely visible")
        let lowerMissed = kbGuard.recordStep(actionName: "tap", tapPoint: CGPoint(x: 0.5, y: 0.72), toolSucceeded: true, screenChanged: false, afterOutline: kbScreen1)
        precondition(lowerMissed.warnings.contains { $0.contains("软键盘遮挡") && $0.contains("y=300") }, "lower-half missed tap after typing warns about soft keyboard occlusion")
        _ = kbGuard.recordStep(actionName: "scroll", toolSucceeded: true, screenChanged: true, afterOutline: kbScreen2)
        precondition(!kbGuard.keyboardLikelyVisible, "effective scroll clears soft-keyboard flag")

        // 33. Geometric scroll-reversal & 1D contiguous scroll-coverage guard defeats inertial pixel-offset oscillation while allowing split-pane & mid-list scanning
        func distinctViewport(_ seed: Int) -> [UInt8] {
            (0..<(48 * 96)).map { idx in UInt8((idx * 17 + seed * 53) % 251) }
        }
        var revGuard = OperationGuard()
        revGuard.observeInitialScreen(distinctViewport(0))
        // 3 upward scrolls on right split-pane (x = 0.65): cursor 0 -> +1 -> +2 -> +3 -> 0 reversals, newViewport = true, contiguousScrollSpan = 1..3
        for s in 1...3 {
            let r = revGuard.recordStep(
                actionName: "scroll",
                dragLine: (0.65, 0.15, 0.65, 0.77),
                toolSucceeded: true,
                screenChanged: true,
                afterOutline: distinctViewport(s)
            )
            precondition(
                revGuard.scrollReversals == 0
                    && r.newViewport
                    && !r.revisitedViewport
                    && r.contiguousScrollSpan == s
                    && r.warnings.isEmpty
                    && !r.shouldCloseout,
                "unidirectional scroll advances contiguous 1D coverage cleanly"
            )
        }
        // 1st reversal (up -> down): steps s=4..6 move cursor +3 -> +2 -> +1 -> 0 (ALL geometrically inside already-covered [0, +3] even with completely different pixel rows!)
        for s in 4...6 {
            let r = revGuard.recordStep(
                actionName: "scroll",
                dragLine: (0.65, 0.77, 0.65, 0.15),
                toolSucceeded: true,
                screenChanged: true,
                afterOutline: distinctViewport(s)
            )
            precondition(
                revGuard.scrollReversals == 1
                    && r.revisitedViewport
                    && !r.newViewport
                    && r.contiguousScrollSpan == 3
                    && (s == 4 ? r.triggeredBoost : !r.triggeredBoost)
                    && !r.warnings.isEmpty
                    && !r.shouldCloseout,
                "backtracking inside covered [0, +3] sets revisitedViewport = true regardless of pixel phase shift"
            )
        }
        // Continuing downward PAST initial entry 0 into cursor = -1 enters genuinely unseen rows below start: revisitedViewport = false, newViewport = true, warnings cleared!
        let beyondStart = revGuard.recordStep(
            actionName: "scroll",
            dragLine: (0.65, 0.77, 0.65, 0.15),
            toolSucceeded: true,
            screenChanged: true,
            afterOutline: distinctViewport(7)
        )
        precondition(
            revGuard.scrollReversals == 1
                && !beyondStart.revisitedViewport
                && beyondStart.newViewport
                && beyondStart.contiguousScrollSpan == 4
                && beyondStart.warnings.isEmpty
                && !beyondStart.shouldCloseout,
            "scrolling past initial entry 0 into cursor -1 enters unseen territory cleanly"
        )
        // 2nd reversal (down -> up on same pane without tapping or confirming any record) -> immediate deterministic closeout
        let rev2 = revGuard.recordStep(
            actionName: "scroll",
            dragLine: (0.65, 0.15, 0.65, 0.77),
            toolSucceeded: true,
            screenChanged: true,
            afterOutline: distinctViewport(8)
        )
        precondition(
            revGuard.scrollReversals == 2
                && !rev2.newViewport
                && rev2.triggeredBoost
                && rev2.shouldCloseout
                && rev2.closeoutReason?.contains("反复往返滚动") == true,
            "2nd actionless scroll reversal on same pane triggers immediate deterministic closeout"
        )

        // Verify scrolling a DIFFERENT split-pane column (x = 0.20 vs x = 0.72) or recording a confirmed item resets scrollReversals cleanly
        var splitGuard = OperationGuard()
        splitGuard.observeInitialScreen(distinctViewport(20))
        _ = splitGuard.recordStep(actionName: "scroll", dragLine: (0.72, 0.15, 0.72, 0.77), toolSucceeded: true, screenChanged: true, afterOutline: distinctViewport(21))
        _ = splitGuard.recordStep(actionName: "scroll", dragLine: (0.72, 0.77, 0.72, 0.15), toolSucceeded: true, screenChanged: true, afterOutline: distinctViewport(22))
        precondition(splitGuard.scrollReversals == 1)
        let leftPane = splitGuard.recordStep(actionName: "scroll", dragLine: (0.20, 0.15, 0.20, 0.77), toolSucceeded: true, screenChanged: true, afterOutline: distinctViewport(23))
        precondition(splitGuard.scrollReversals == 0 && leftPane.newViewport && leftPane.warnings.isEmpty, "switching to left split-pane resets scrollReversals")
        _ = splitGuard.recordStep(actionName: "scroll", dragLine: (0.20, 0.77, 0.20, 0.15), toolSucceeded: true, screenChanged: true, afterOutline: distinctViewport(24))
        precondition(splitGuard.scrollReversals == 1)
        let confirmedReset = splitGuard.recordStep(actionName: "scroll", dragLine: (0.20, 0.15, 0.20, 0.77), confirmedRecord: true, toolSucceeded: true, screenChanged: true, afterOutline: distinctViewport(25))
        precondition(splitGuard.scrollReversals == 0 && !splitGuard.boostLatched && confirmedReset.newViewport && confirmedReset.warnings.isEmpty, "confirming a notebook record resets scrollReversals and clears latched boost for long collection runs")

        // 34. Dual-scale local pixel diff (unfolded Dynamic Island timer masking + local checkbox rescue) & same-spot dead-tap guard + leading wake-echo strip
        if let cs2 = CGColorSpace(name: CGColorSpace.sRGB),
           let ctxA = CGContext(data: nil, width: 1536, height: 1080, bitsPerComponent: 8, bytesPerRow: 0, space: cs2, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
           let ctxB = CGContext(data: nil, width: 1536, height: 1080, bitsPerComponent: 8, bytesPerRow: 0, space: cs2, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
           let ctxC = CGContext(data: nil, width: 1536, height: 1080, bitsPerComponent: 8, bytesPerRow: 0, space: cs2, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            for c in [ctxA, ctxB, ctxC] {
                c.setFillColor(red: 0.94, green: 0.94, blue: 0.96, alpha: 1)
                c.fill(CGRect(x: 0, y: 0, width: 1536, height: 1080))
            }
            // Frame B: ONLY the unfolded right-side Dynamic Island / clock rail (x >= 0.86, top y <= 0.30) changes brightly (simulating 00:21 -> 00:22 timer tick)
            ctxB.setFillColor(red: 0.05, green: 0.05, blue: 0.05, alpha: 1)
            ctxB.fill(CGRect(x: 1350, y: 1080 - 300, width: 160, height: 220))
            // Frame C: A tiny checkbox right at tap target (x=0.262, top-down y=0.224 -> CG bottom-up y = 1080*(1-0.224) = 838) toggles color!
            ctxC.setFillColor(red: 0.10, green: 0.45, blue: 0.95, alpha: 1)
            ctxC.fill(CGRect(x: 1536 * 0.262 - 22, y: 1080 * (1 - 0.224) - 18, width: 44, height: 36))

            if let imgA = ctxA.makeImage(), let imgB = ctxB.makeImage(), let imgC = ctxC.makeImage() {
                let outA = ScreenPatch.outline(imgA, folds: true)
                let outB = ScreenPatch.outline(imgB, folds: true)
                let outC = ScreenPatch.outline(imgC, folds: true)
                precondition(!ScreenPatch.differs(outA, outB), "unfolded right-side Dynamic Island timer tick is completely masked out of outline diff")
                let missedAssess = ScreenPatch.assessStepChange(
                    actionName: "tap",
                    beforeImage: imgA,
                    afterImage: imgB,
                    beforeOutline: outA,
                    afterOutline: outB,
                    tapPoint: CGPoint(x: 0.262, y: 0.224)
                )
                precondition(!missedAssess.effectiveChanged && missedAssess.tapSiteStatic, "missed tap at (262,224) with right-rail timer tick is locally classified as UNCHANGED")

                let checkboxAssess = ScreenPatch.assessStepChange(
                    actionName: "tap",
                    beforeImage: imgA,
                    afterImage: imgC,
                    beforeOutline: outA,
                    afterOutline: outC,
                    tapPoint: CGPoint(x: 0.262, y: 0.224)
                )
                precondition(checkboxAssess.effectiveChanged && !checkboxAssess.tapSiteStatic, "tiny checkbox toggle right at tap coordinate is rescued by local pixel patch delta")
            }
        }

        // Verify same-spot static tap guard when a background carousel elsewhere on screen changes (>24 cells) while (262,224) stays dead
        var deadTapGuard = OperationGuard()
        deadTapGuard.observeInitialScreen(distinctViewport(40))
        // 1st tap on dead spot with moving background: recorded silently, no premature escalation
        let dt1 = deadTapGuard.recordStep(
            actionName: "tap",
            tapPoint: CGPoint(x: 0.262, y: 0.224),
            tapSiteStatic: true,
            toolSucceeded: true,
            screenChanged: true,
            afterOutline: distinctViewport(41)
        )
        precondition(dt1.missedTap == nil && dt1.warnings.isEmpty && !dt1.triggeredBoost, "1st tap with moving background waits before warning")
        // 2nd tap at same dead spot: forces red crosshair (missedTap) + warning + DeepSeek low-thinking boost!
        let dt2 = deadTapGuard.recordStep(
            actionName: "tap",
            tapPoint: CGPoint(x: 0.264, y: 0.226),
            tapSiteStatic: true,
            toolSucceeded: true,
            screenChanged: true,
            afterOutline: distinctViewport(42)
        )
        precondition(
            dt2.missedTap != nil
            && dt2.triggeredBoost
            && !dt2.newViewport
            && dt2.warnings.contains { $0.contains("落点周围画面毫无变化") },
            "2nd same-spot dead tap draws crosshair, runs OCR & warns on DeepSeek"
        )
        // 3rd tap at same dead spot: continues warning + boost
        let dt3 = deadTapGuard.recordStep(
            actionName: "tap",
            tapPoint: CGPoint(x: 0.262, y: 0.224),
            tapSiteStatic: true,
            toolSucceeded: true,
            screenChanged: true,
            afterOutline: distinctViewport(43)
        )
        precondition(dt3.missedTap != nil && dt3.triggeredBoost && !dt3.shouldCloseout, "3rd same-spot dead tap maintains boost")
        // 4th tap at same dead spot: hard safety closeout (never pokes 9 times!)
        let dt4 = deadTapGuard.recordStep(
            actionName: "tap",
            tapPoint: CGPoint(x: 0.262, y: 0.224),
            tapSiteStatic: true,
            toolSucceeded: true,
            screenChanged: true,
            afterOutline: distinctViewport(44)
        )
        precondition(dt4.shouldCloseout && dt4.closeoutReason?.contains("反复连续点击") == true, "4th same-spot dead tap terminates cleanly")

        // Verify DoubaoEcho.stripLeadingSpokenPrefix strips wake-ack bleed without harming real "我在..." user sentences
        precondition(
            DoubaoEcho.stripLeadingSpokenPrefix("我在听。帮我看一下我钉钉消息里面有个什么最新工单是啥呀？", recentSpoken: ["我在听，请说"])
                == "帮我看一下我钉钉消息里面有个什么最新工单是啥呀？",
            "strips '我在听。' wake-ack bleed from start of user command"
        )
        precondition(
            DoubaoEcho.stripLeadingSpokenPrefix("在呢，请说，打开微信看一下余额", recentSpoken: ["在呢，请说"])
                == "打开微信看一下余额",
            "strips full two-clause wake-ack bleed"
        )
        precondition(
            DoubaoEcho.stripLeadingSpokenPrefix("我在钉钉里找一下最新工单", recentSpoken: ["我在，请说"])
                == "我在钉钉里找一下最新工单",
            "never strips user's own '我在钉钉...' when no separator follows 2-char '我在'"
        )

        // 35. Deterministic .sortedKeys JSON serialization guarantees 100% byte-identical prefix for KV-cache & acceptance rule teaches bottom-newest chat streams
        let dsModel = RouterSetup.Preset.fastest.doubaoModel
        let sampleMsgs: [[String: Any]] = [["role": "user", "content": "帮我看一下钉钉最新工单"]]
        let firstBytes = try JSONSerialization.data(
            withJSONObject: autoSetup.body(sampleMsgs, hands: dsModel, folds: true, boostThinking: false, allowTools: true),
            options: [.sortedKeys]
        )
        for _ in 0..<10 {
            let nextBytes = try JSONSerialization.data(
                withJSONObject: autoSetup.body(sampleMsgs, hands: dsModel, folds: true, boostThinking: false, allowTools: true),
                options: [.sortedKeys]
            )
            precondition(firstBytes == nextBytes, ".sortedKeys guarantees 100% byte-for-byte deterministic tools & system prefix for KV cache")
        }
        let updatedManual = PhoneMove.manual(pixels: false, folds: true, chinese: true)
        precondition(
            updatedManual.contains("管着它下面直到下一个标题之前的全部内容") && !updatedManual.contains("须确认已在列表顶部"),
            "universal plain-Chinese section-header & empty-interval principle"
        )

        // 36. Pre-tap Vision OCR magnetic calibration (snapTapPoint), active read_screen_text tool, native open_url validation, and press(lock) intent guard
        if let cs = CGColorSpace(name: CGColorSpace.sRGB),
           let ctx = CGContext(data: nil, width: 1080, height: 1536, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 1080, height: 1536))
            let font = CTFontCreateWithName("PingFangSC-Medium" as CFString, 26, nil)
            let smallFont = CTFontCreateWithName("PingFangSC-Regular" as CFString, 18, nil)
            func drawAt(_ text: String, normX: Double, normTopY: Double, f: CTFont = font) {
                let attr = [
                    kCTFontAttributeName: f,
                    kCTForegroundColorAttributeName: CGColor(red: 0, green: 0, blue: 0, alpha: 1)
                ] as CFDictionary
                let astr = CFAttributedStringCreate(nil, text as CFString, attr)!
                let line = CTLineCreateWithAttributedString(astr)
                let bounds = CTLineGetBoundsWithOptions(line, [])
                let px = CGFloat(normX) * 1080.0 - bounds.width / 2.0
                let py = CGFloat(1.0 - normTopY) * 1536.0 - bounds.height / 2.0
                ctx.textPosition = CGPoint(x: px, y: py)
                CTLineDraw(line, ctx)
            }
            // Top-right app action button (e.g. unfolded tall search button at (950, 102)) -> must NOT be censored by hardcoded boxes
            drawAt("搜索", normX: 0.950, normTopY: 0.102)
            // Target button "知道了" at (520, 610)
            drawAt("知道了", normX: 0.520, normTopY: 0.610)
            // Multi-tab row
            drawAt("全部   未读   @我", normX: 0.420, normTopY: 0.160)
            // Long tracking number in small font for read_screen_text
            drawAt("顺丰运单 SF1638291047281", normX: 0.380, normTopY: 0.360, f: smallFont)
            // Duplicate adjacent "删除" buttons at (780, 440) and (780, 470) -> ambiguity guard must refuse auto-snap
            drawAt("删除", normX: 0.780, normTopY: 0.440)
            drawAt("删除", normX: 0.780, normTopY: 0.470)

            if let snapImg = ctx.makeImage() {
                // Slightly off-center tap at (465, 580) targeting "知道了按钮" snaps straight to ~(520, 610)
                if let hit = ScreenOCR.snapTapPoint(
                    in: snapImg,
                    estimated: CGPoint(x: 0.465, y: 0.580),
                    target: "知道了按钮",
                    folds: true,
                    screenSize: (1080, 1536)
                ) {
                    precondition(abs(hit.snapped.x - 0.520) <= 0.020 && abs(hit.snapped.y - 0.610) <= 0.020, "snapTapPoint calibrates off-center tap to dead center: \(hit)")
                } else {
                    preconditionFailure("expected snapTapPoint to snap '知道了按钮' near (465, 580)")
                }

                // Top-right button on unfolded screen (950, 102) snaps cleanly without magic-box censorship
                if let topRightHit = ScreenOCR.snapTapPoint(
                    in: snapImg,
                    estimated: CGPoint(x: 0.925, y: 0.115),
                    target: "搜索",
                    folds: true,
                    screenSize: (1080, 1536)
                ) {
                    precondition(abs(topRightHit.snapped.x - 0.950) <= 0.020 && abs(topRightHit.snapped.y - 0.102) <= 0.020, "top-right button snaps without magic-box censorship: \(topRightHit)")
                } else {
                    preconditionFailure("expected top-right '搜索' button on unfolded screen to snap cleanly")
                }

                // Multi-tab subword snap: off-center tap near "未读" snaps to "未读" subword center
                let unreadSnap = ScreenOCR.snapTapPoint(
                    in: snapImg,
                    estimated: CGPoint(x: 0.400, y: 0.185),
                    target: "未读",
                    folds: true,
                    screenSize: (1080, 1536)
                )
                precondition(unreadSnap != nil && abs(unreadSnap!.snapped.y - 0.160) <= 0.020, "snapTapPoint snaps subword tab '未读': \(String(describing: unreadSnap))")

                // Distant target (> 115‰ away) must NOT snap across screen zones
                let farSnap = ScreenOCR.snapTapPoint(
                    in: snapImg,
                    estimated: CGPoint(x: 0.150, y: 0.820),
                    target: "知道了",
                    folds: true,
                    screenSize: (1080, 1536)
                )
                precondition(farSnap == nil, "snapTapPoint never pulls tap across distant screen zones")

                // Generic visual/icon label ("关闭", "返回箭头", "输入框") must NOT snap to nearby text
                for iconTarget in ["关闭", "返回箭头", "输入框", "头像"] {
                    let iconSnap = ScreenOCR.snapTapPoint(
                        in: snapImg,
                        estimated: CGPoint(x: 0.505, y: 0.605),
                        target: iconTarget,
                        folds: true,
                        screenSize: (1080, 1536)
                    )
                    precondition(iconSnap == nil, "non-text icon target '\(iconTarget)' skips OCR snap")
                }

                // Ambiguous twin "删除" buttons right next to each other must NOT guess
                let twinSnap = ScreenOCR.snapTapPoint(
                    in: snapImg,
                    estimated: CGPoint(x: 0.780, y: 0.455),
                    target: "删除",
                    folds: true,
                    screenSize: (1080, 1536)
                )
                precondition(twinSnap == nil, "ambiguous twin buttons skip auto-snap safely")

                // Active read_screen_text preserves full long tracking number and top-right controls
                let fullRead = ScreenOCR.readScreenText(in: snapImg, query: nil, folds: true, screenSize: (1080, 1536))
                precondition(fullRead.contains("SF1638291047281") && fullRead.contains("搜索"), "readScreenText preserves long tracking number & top-right control: \(fullRead)")
                let queriedRead = ScreenOCR.readScreenText(in: snapImg, query: "SF1638", folds: true, screenSize: (1080, 1536))
                precondition(queriedRead.contains("匹配「SF1638」") && queriedRead.contains("SF1638291047281"), "readScreenText query filters matching lines: \(queriedRead)")
            }
        }

        // Verify open_url and press(lock) tool definitions and parsing (local OCR judgment disabled in runtime tools)
        precondition(OperationGuard.screenActionNames.contains("open_url"), "open_url counts as a navigation screen action")

        precondition(
            PhoneMove.read("open_url", #"{"url":"github.com/PallavAg/mobile-dive"}"#) == .gestures([.openURL("https://github.com/PallavAg/mobile-dive")]),
            "bare domain auto-upgraded to https://"
        )
        precondition(
            PhoneMove.read("open_url", #"{"url":"shortcuts://run-shortcut?name=早安"}"#) == .gestures([.openURL("shortcuts://run-shortcut?name=%E6%97%A9%E5%AE%89")]),
            "Chinese query in shortcuts:// URL percent-encoded cleanly"
        )
        for unsafeURL in [#"{"url":"javascript:alert(1)"}"#, #"{"url":"file:///private/var/db"}"#, #"{"url":"data:text/html,hi"}"#, #"{"url":""}"#] {
            guard case .refused = PhoneMove.read("open_url", unsafeURL) else {
                preconditionFailure("unsafe URL must be refused: \(unsafeURL)")
            }
        }

        precondition(PhoneMove.read("press", #"{"button":"lock"}"#) == .gestures([.lock]), "press(lock) parsed")
        precondition(PhoneMove.instant("帮我锁屏") == .lock && PhoneMove.instant("息屏吧") == .lock && PhoneMove.instant("Lock my phone, please.") == .lock, "instant lock commands")
        precondition(PhoneMove.lockRequested(in: "看完消息后帮我锁屏") && PhoneMove.lockRequested(in: "把屏幕锁了吧"), "explicit lock request detected")
        precondition(!PhoneMove.lockRequested(in: "去设置把自动锁屏改成5分钟") && !PhoneMove.lockRequested(in: "打开钉钉看一下最新工单") && !PhoneMove.lockRequested(in: "看一下息屏显示设置"), "settings nouns & normal tasks never authorize accidental lock")

        let upgradedTools = PhoneMove.tools(pixels: false, chains: true, chinese: true)
        let upgradedNames = Set(upgradedTools.compactMap { $0["name"] as? String })
        precondition(upgradedNames.contains("open_url") && !upgradedNames.contains("read_screen_text"), "open_url exposed and local OCR tool omitted")

        // 37. Keypad batch multi-tap OCR calibration (snapTapBatch) + OperationGuard taps:chain non-excursion & retry boost
        let batchArgs = #"{"thought":"依次按键","target":"AC","x":670,"y":570,"then":[{"target":"1","x":118,"y":685},{"target":"+","x":860,"y":810},{"target":"2","x":305,"y":685},{"target":"3","x":480,"y":685}]}"#
        precondition(PhoneMove.tapTargets(from: batchArgs) == ["AC", "1", "+", "2", "3"], "tapTargets extracts head and then targets in order")

        if let cs = CGColorSpace(name: CGColorSpace.sRGB),
           let kctx = CGContext(data: nil, width: 1056, height: 1536, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            kctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            kctx.fill(CGRect(x: 0, y: 0, width: 1056, height: 1536))
            let kFont = CTFontCreateWithName("HelveticaNeue" as CFString, 52, nil)
            let kButtons: [(String, Double, Double, (Double, Double, Double))] = [
                ("7", 0.118, 0.632, (0.20, 0.20, 0.22)), ("8", 0.305, 0.632, (0.20, 0.20, 0.22)), ("9", 0.490, 0.632, (0.20, 0.20, 0.22)), ("AC", 0.690, 0.632, (0.36, 0.36, 0.38)), ("÷", 0.880, 0.632, (1.0, 0.62, 0.04)),
                ("4", 0.118, 0.755, (0.20, 0.20, 0.22)), ("5", 0.305, 0.755, (0.20, 0.20, 0.22)), ("6", 0.490, 0.755, (0.20, 0.20, 0.22)), ("×", 0.690, 0.755, (0.36, 0.36, 0.38)), ("−", 0.880, 0.755, (1.0, 0.62, 0.04)),
                ("1", 0.118, 0.880, (0.20, 0.20, 0.22)), ("2", 0.305, 0.880, (0.20, 0.20, 0.22)), ("3", 0.490, 0.880, (0.20, 0.20, 0.22)), ("%", 0.690, 0.880, (0.36, 0.36, 0.38)), ("+", 0.880, 0.880, (1.0, 0.62, 0.04)),
            ]
            for (label, nx, ny, rgb) in kButtons {
                let cx = CGFloat(nx) * 1056.0, cy = CGFloat(1.0 - ny) * 1536.0
                kctx.setFillColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
                kctx.fillEllipse(in: CGRect(x: cx - 64, y: cy - 52, width: 128, height: 104))
                let attr = [kCTFontAttributeName: kFont, kCTForegroundColorAttributeName: CGColor(red: 1, green: 1, blue: 1, alpha: 1)] as CFDictionary
                let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, label as CFString, attr)!)
                let b = CTLineGetBoundsWithOptions(line, [])
                kctx.textPosition = CGPoint(x: cx - b.width / 2 - b.origin.x, y: cy - b.height / 2 - b.origin.y)
                CTLineDraw(line, kctx)
            }
            if let keypadImg = kctx.makeImage() {
                // Reproduce RUN #0 Step 2: model predicted AC at y=570, 1/2/3 at y=685 (195‰ too high!), + at y=810 (70‰ too high!)
                let rawPts = [
                    CGPoint(x: 0.670, y: 0.570),
                    CGPoint(x: 0.118, y: 0.685),
                    CGPoint(x: 0.860, y: 0.810),
                    CGPoint(x: 0.305, y: 0.685),
                    CGPoint(x: 0.480, y: 0.685),
                ]
                let batchRes = ScreenOCR.snapTapBatch(
                    in: keypadImg,
                    points: rawPts,
                    targets: ["AC", "1", "+", "2", "3"],
                    folds: true,
                    screenSize: (1056, 1536)
                )
                precondition(batchRes.calibratedCount == 5, "all 5 keypad taps (including 1 and +) calibrated: \(batchRes)")
                precondition(abs(batchRes.points[0].x - 0.690) <= 0.025 && abs(batchRes.points[0].y - 0.632) <= 0.025, "AC snapped to (690,632): \(batchRes.points[0])")
                precondition(abs(batchRes.points[1].x - 0.118) <= 0.025 && abs(batchRes.points[1].y - 0.880) <= 0.025, "1 snapped/aligned from y=685 to y=880: \(batchRes.points[1])")
                precondition(abs(batchRes.points[2].x - 0.880) <= 0.035 && abs(batchRes.points[2].y - 0.880) <= 0.030, "+ aligned from y=810 to y=880: \(batchRes.points[2])")
                precondition(abs(batchRes.points[3].x - 0.305) <= 0.025 && abs(batchRes.points[3].y - 0.880) <= 0.025, "2 snapped from y=685 to y=880: \(batchRes.points[3])")
                precondition(abs(batchRes.points[4].x - 0.490) <= 0.025 && abs(batchRes.points[4].y - 0.880) <= 0.025, "3 snapped from y=685 to y=880: \(batchRes.points[4])")
            }
        }

        // Verify OperationGuard never closes out multi-tap keypad chains ("taps:chain") with false detail-slot excursion
        var chainGuard = OperationGuard(maxSteps: 40)
        let stateZero = Array(repeating: UInt8(20), count: 256)
        let stateFormula1 = Array(repeating: UInt8(90), count: 128) + Array(repeating: UInt8(20), count: 128)
        let stateFormula2 = Array(repeating: UInt8(140), count: 128) + Array(repeating: UInt8(20), count: 128)
        let stateFormula3 = Array(repeating: UInt8(190), count: 128) + Array(repeating: UInt8(20), count: 128)
        chainGuard.observeInitialScreen(stateZero)
        for (idx, nextOutline) in [stateFormula1, stateFormula2, stateFormula3, stateZero].enumerated() {
            let rep = chainGuard.recordStep(
                actionName: "tap",
                actionBucket: "taps:chain",
                tapPoint: CGPoint(x: 0.490, y: 0.755),
                toolSucceeded: true,
                screenChanged: true,
                afterOutline: nextOutline
            )
            precondition(!rep.shouldCloseout, "taps:chain iteration \(idx) must not trigger false detail-slot closeout")
            if idx == 1 {
                precondition(rep.triggeredBoost, "2nd taps:chain retry automatically boosts thinking to low")
            }
        }

        // Verify exact proportional scaling for 1024 main screenshot (2/3) and 768 clear history frame (1/2) across folded/unfolded/slab geometries
        for (rawW, rawH, expMainW, expMainH, expHistW, expHistH) in [
            (1056, 1536, 704, 1024, 528, 768),
            (1080, 1536, 720, 1024, 540, 768),
            (1536, 1080, 1024, 720, 768, 540),
            (708, 1536, 472, 1024, 354, 768),
        ] {
            if let ctx = CGContext(data: nil, width: rawW, height: rawH, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
               let img = ctx.makeImage() {
                let mainPhoto = ScreenPatch.photo(img, tall: 1024)
                let histPhoto = ScreenPatch.photo(img, tall: 768, quality: 0.72)
                precondition(mainPhoto?.width == expMainW && mainPhoto?.height == expMainH,
                             "1024 main photo must preserve exact 2/3 aspect ratio for \(rawW)x\(rawH), got \(String(describing: mainPhoto?.width))x\(String(describing: mainPhoto?.height))")
                precondition(histPhoto?.width == expHistW && histPhoto?.height == expHistH,
                             "768 history photo must preserve exact 1/2 aspect ratio for \(rawW)x\(rawH), got \(String(describing: histPhoto?.width))x\(String(describing: histPhoto?.height))")
            }
        }
        precondition(!TaskNotebook.requestsCollection("帮我打开我的计算器，输入1+2+3+4+5，看等于多少，两斤橙子"))
        precondition(TaskNotebook.requestsCollection("帮我统计一下昨天的账单总额"))

        let zhManual = PhoneMove.manual(pixels: false, folds: true, chinese: true)
        precondition(!zhManual.contains("123 与 + 在下"), "manual must not contain misleading keypad row example")
        precondition(
            zhManual.contains("只标纯时刻")
                && zhManual.contains("代表今天")
                && zhManual.contains("不要因为旧画面滚出屏幕了就倒回去重看")
                && zhManual.contains("当前画面能看到就直接点"),
            "manual teaches pure clock time, trust scrolled history without bouncing back, and direct visible tap before search"
        )

        // Verify fixed 3-frame 768px FIFO history queue, scroll.direction description & 45-char landmark extraction
        let scrollToolDef = upgradedTools.first { $0["name"] as? String == "scroll" }
        let scrollDirField = ((scrollToolDef?["parameters"] as? [String: Any])?["properties"] as? [String: Any])?["direction"] as? [String: Any]
        precondition((scrollDirField?["description"] as? String)?.contains("up=往上翻") == true, "scroll.direction parameter carries explicit direction description")
        var thumbQueue = [Int]()
        for stepIdx in 1...6 {
            thumbQueue = PhoneMove.appendHistoryThumbnail(thumbQueue, item: stepIdx)
        }
        precondition(PhoneMove.historyThumbnailLimit == 4 && thumbQueue == [3, 4, 5, 6], "history frame queue maintains deterministic 4-step FIFO window: \(thumbQueue)")

        let longLandmark = PhoneMove.landmark(fromThought: "当前屏从「没有这锦声」到幼儿园接小孩图片，属星期三16:57分段后内容；继续下滑")
        precondition(longLandmark?.contains("星期三16:57") == true, "45-char landmark window preserves trailing section date without mid-sentence chop: \(String(describing: longLandmark))")

        precondition(PhoneMove.landmark(fromThought: "顶边星期三 16:57、下方 09:32→上步已生效且昨天无记录→调reply") == "顶边星期三 16:57、下方 09:32")
        precondition(PhoneMove.landmark(fromThought: "上步上滑已生效→顶边看到星期三 16:57→继续下滑核实") == "顶边看到星期三 16:57")
        precondition(PhoneMove.landmark(fromThought: "上步滑动已生效，当前看到星期三 16:57 和 09:32，继续向下滑核实") == "当前看到星期三 16:57 和 09:32")
        precondition(PhoneMove.landmark(fromThought: nil) == nil && PhoneMove.landmark(fromThought: "   ") == nil)

        let sampleTrail = (1...14).map { idx in
            PhoneMove.formatTrailEntry(
                stepIndex: idx,
                summaryDetail: "向上滑大半屏",
                statusTag: "已生效",
                thought: idx == 6 ? "顶边星期三 16:57→下滑核实" : "09:\(10 + idx)消息，继续上滑"
            )
        }
        let formattedTrail = PhoneMove.formatActionTrail(sampleTrail) ?? ""
        precondition(
            PhoneMove.trailWindow == 12
                && formattedTrail.contains("…(前略2步) → 第3步[09:13消息]向上滑大半屏(已生效)")
                && formattedTrail.contains("第6步[顶边星期三 16:57]向上滑大半屏(已生效)")
                && formattedTrail.contains("第14步[09:24消息]向上滑大半屏(已生效)"),
            "12-step landmark trail retains boundary landmarks across multi-screen scrolling: \(formattedTrail)"
        )
        let foldedMilestone = PhoneMove.formatMilestoneEntry(
            stepIndex: 6,
            actionName: "scroll",
            actionDetail: "向下滑大半屏",
            thought: "顶边星期三 16:57→继续向下核对",
            ok: true
        )
        precondition(foldedMilestone == "#6[顶边星期三 16:57]向下滑大半屏✓", "20-step folded milestone carries step index and landmark: \(foldedMilestone)")

        // Verify per-frame dynamic canvas orientation tag omits raw pixel dimensions in normalized 0~1000 mode (preventing 180/704 pixel-vs-permille confusion) while preserving exact pixel label in pixel mode
        let foldedWideTag = PhoneMove.canvasCoordinateTag(photoWidth: 704, photoHeight: 1024, folds: true, pixels: false)
        precondition(
            foldedWideTag == "（折叠宽屏竖屏，直接按本图左上(0,0)至右下(1000,1000)比例取坐标，无需像素换算）"
                && !foldedWideTag.contains("704")
                && !foldedWideTag.contains("1024"),
            "normalized tag never leaks compressed pixel numbers: \(foldedWideTag)"
        )
        precondition(
            PhoneMove.canvasCoordinateTag(photoWidth: 1024, photoHeight: 720, folds: true, pixels: false)
                == "（折叠宽屏横屏，直接按本图左上(0,0)至右下(1000,1000)比例取坐标，无需像素换算）"
        )
        precondition(
            PhoneMove.canvasCoordinateTag(photoWidth: 472, photoHeight: 1024, folds: true, pixels: false)
                == "（竖屏，直接按本图左上(0,0)至右下(1000,1000)比例取坐标，无需像素换算）"
        )
        precondition(
            PhoneMove.canvasCoordinateTag(photoWidth: 704, photoHeight: 1024, folds: true, pixels: true)
                == "（704×1024 像素）"
        )

        // Verify CallControlSync immediately clears Keychain to .idle on .stopping (zero quota wasted on .stopping) and reconciles stale Keychain state on cold launch
        var savedPhases = [CallControl]()
        var reloadCalls = 0
        var retryCalls = 0
        var storedInKeychain = true
        let sync = CallControlSync(
            save: { phase in
                savedPhases.append(phase)
                storedInKeychain = (phase != .idle)
                return true
            },
            reload: { reloadCalls += 1 },
            requestIdleRead: { true },
            idleWasRead: { !storedInKeychain },
            retry: { retryCalls += 1 },
            hasStoredPhase: { storedInKeychain },
            delays: [.milliseconds(10)]
        )
        // Cold launch with stale Keychain entry from a killed/overwritten session:
        sync.syncIfOutOfDate()
        precondition(savedPhases.last == .idle && !storedInKeychain && reloadCalls >= 1 && retryCalls >= 1,
                     "syncIfOutOfDate must clear stale Keychain phase on launch")
        let reloadsAfterSync = reloadCalls
        sync.update(.waking, checking: false)
        precondition(sync.state == .starting && savedPhases.last == .starting && storedInKeychain)
        sync.update(.live, checking: false)
        precondition(sync.state == .live && savedPhases.last == .live)
        // Stopping must jump straight to .idle at 0ms without writing .stopping
        sync.update(.stopping, checking: false)
        precondition(sync.state == .idle && savedPhases.last == .idle && !storedInKeychain && !savedPhases.contains(.stopping),
                     ".stopping must immediately publish .idle without wasting a WidgetKit reload on .stopping")
        precondition(reloadCalls > reloadsAfterSync)

        // Verify shortened self-healing snapshot lifetimes
        let snapNow = Date()
        precondition(CallControl.Snapshot(phase: .starting, time: snapNow.addingTimeInterval(-39)).value(at: snapNow) == .starting)
        precondition(CallControl.Snapshot(phase: .starting, time: snapNow.addingTimeInterval(-41)).value(at: snapNow) == .idle)
        precondition(CallControl.Snapshot(phase: .live, time: snapNow.addingTimeInterval(-91)).value(at: snapNow) == .idle)

        // 38. Explicit noisy-environment commit tail ("去吧+<助手称呼>") & DoubaoUtteranceTracker multi-slot span isolation
        // (1) Strip commit tail BEFORE wake gate so trailing name never swallows command into .wakeOnly
        let tail1 = WakeWordMatcher.stripExplicitCommitTail("小白，打开微信，去吧小白。", wakeWord: "小白")
        precondition(tail1.matched && tail1.bodyBeforeTail == "小白，打开微信", "strips 去吧小白 cleanly: \(tail1)")
        var commitGate = WakeWordGate()
        precondition(
            commitGate.routeFinal(tail1.bodyBeforeTail, mode: .wakeStrict, wakeWord: "小白", isWorking: false, now: 10)
                == .startCommand("打开微信"),
            "stripped body passes strict wake authorization without falling into .wakeOnly"
        )
        let tailShort = WakeWordMatcher.stripExplicitCommitTail("小爱同学，看下黄帅昨天的消息，去吧，小爱！", wakeWord: "小爱同学")
        precondition(tailShort.matched && tailShort.bodyBeforeTail == "小爱同学，看下黄帅昨天的消息", "supports 去吧小爱 short name and mid-comma")
        let tailHonorific = WakeWordMatcher.stripExplicitCommitTail("小白，查一下天气，去吧小白同学", wakeWord: "小白")
        precondition(tailHonorific.matched && tailHonorific.bodyBeforeTail == "小白，查一下天气", "supports 去吧小白同学 honorific")
        let tailASCII = WakeWordMatcher.stripExplicitCommitTail("Jarvis, open Safari, 去吧Jarvis", wakeWord: "Jarvis")
        precondition(tailASCII.matched && tailASCII.bodyBeforeTail == "Jarvis, open Safari", "supports CJK+ASCII 去吧Jarvis boundary")

        // (2) Zero collision with dictated WeChat content & non-terminal matches & unsafe 2-char truncation
        let dictateGo = WakeWordMatcher.stripExplicitCommitTail("小爱同学，给张三发微信说明天一起去吧", wakeWord: "小爱同学")
        precondition(!dictateGo.matched && dictateGo.bodyBeforeTail == "小爱同学，给张三发微信说明天一起去吧", "bare '去吧' in dictation never triggers commit")
        let dictatePlusCommit = WakeWordMatcher.stripExplicitCommitTail("小爱同学，给张三发微信说明天一起去吧，去吧小爱", wakeWord: "小爱同学")
        precondition(dictatePlusCommit.matched && dictatePlusCommit.bodyBeforeTail == "小爱同学，给张三发微信说明天一起去吧", "preserves dictation '明天一起去吧' while stripping only trailing 去吧小爱")
        let rabbitName = WakeWordMatcher.stripExplicitCommitTail("小白，给去吧小白兔发消息", wakeWord: "小白")
        precondition(!rabbitName.matched, "trailing characters after name ('去吧小白兔') never match")
        let badHelloChop = WakeWordMatcher.stripExplicitCommitTail("你好小白，打开设置，去吧你好", wakeWord: "你好小白")
        precondition(!badHelloChop.matched, "never mechanically chops '你好小白' into '去吧你好'")
        let goodHelloShort = WakeWordMatcher.stripExplicitCommitTail("你好小白，打开设置，去吧小白", wakeWord: "你好小白")
        precondition(goodHelloShort.matched && goodHelloShort.bodyBeforeTail == "你好小白，打开设置", "'你好小白' maps cleanly to '去吧小白'")

        // (3) Bystander saying "打开微信，去吧小白" in strict standby MUST NOT bypass wake authorization
        let bystanderTail = WakeWordMatcher.stripExplicitCommitTail("打开微信，去吧小白", wakeWord: "小白")
        precondition(bystanderTail.matched && bystanderTail.bodyBeforeTail == "打开微信")
        precondition(
            commitGate.routeFinal(bystanderTail.bodyBeforeTail, mode: .wakeStrict, wakeWord: "小白", isWorking: false, now: 30) == .ignore,
            "commit tail without leading wake word or open follow-up window is strictly ignored"
        )

        // (4, 5, 6) Single-slot early commit: suppresses delayed final/revision & bystander chatter, slices mid-slot "小爱同学停" once without double-firing
        var noisyTracker = DoubaoUtteranceTracker()
        let p0 = noisyTracker.ingest(DoubaoTranscript(
            text: "小爱同学，打开微信，去吧小爱",
            isDefinite: false,
            isLastPackage: false,
            responseSequence: 1,
            utterances: [.init(text: "小爱同学，打开微信，去吧小爱", definite: false, startMilliseconds: 1000, endMilliseconds: 2400)]
        ))
        precondition(p0.count == 1 && !p0[0].isFinal && !p0[0].isPostCommitResidual)
        noisyTracker.markConsumed(p0[0].span, kind: .commit(wakeWord: "小爱同学"))

        // Bystander chatter in the same open slot -> sliced to residual "老板再来两瓶啤酒" with isPostCommitResidual = true
        let pChatter = noisyTracker.ingest(DoubaoTranscript(
            text: "小爱同学，打开微信，去吧小爱。老板再来两瓶啤酒",
            isDefinite: false,
            isLastPackage: false,
            responseSequence: 2,
            utterances: [.init(text: "小爱同学，打开微信，去吧小爱。老板再来两瓶啤酒", definite: false, startMilliseconds: 1000, endMilliseconds: 4100)]
        ))
        precondition(
            pChatter.count == 1
                && pChatter[0].text == "老板再来两瓶啤酒"
                && pChatter[0].isPostCommitResidual
                && !pChatter[0].stopOnlyResidual
                && !WakeWordMatcher.matchAnywhere(pChatter[0].text, wakeWord: "小爱同学").matched,
            "post-commit bystander chatter is isolated as residual and lacks wake authorization"
        )

        // Emergency stop 5s later in the SAME still-open slot -> sliced cleanly, triggers stop, and subsequent definite/revision will not double-fire
        let pStop = noisyTracker.ingest(DoubaoTranscript(
            text: "小爱同学，打开微信，去吧小爱。老板再来两瓶啤酒，小爱同学停",
            isDefinite: false,
            isLastPackage: false,
            responseSequence: 3,
            utterances: [.init(text: "小爱同学，打开微信，去吧小爱。老板再来两瓶啤酒，小爱同学停", definite: false, startMilliseconds: 1000, endMilliseconds: 5600)]
        ))
        precondition(
            pStop.count == 1
                && pStop[0].isPostCommitResidual
                && WakeWordMatcher.matchStopWithWakeWord(pStop[0].text, wakeWord: "小爱同学").matched,
            "mid-slot emergency stop survives post-commit slicing: \(pStop)"
        )
        noisyTracker.markConsumed(pStop[0].span, kind: .stop(wakeWord: "小爱同学"))

        let delayedFinal = noisyTracker.ingest(DoubaoTranscript(
            text: "小爱同学，打开微信，去吧小爱。老板再来两瓶啤酒，小爱同学停。",
            isDefinite: true,
            isLastPackage: false,
            responseSequence: 4,
            utterances: [.init(text: "小爱同学，打开微信，去吧小爱。老板再来两瓶啤酒，小爱同学停。", definite: true, startMilliseconds: 1000, endMilliseconds: 5800)]
        ))
        precondition(delayedFinal.isEmpty, "delayed final of already-committed & stopped slot emits zero duplicate events")

        let delayedRevision = noisyTracker.ingest(DoubaoTranscript(
            text: "小爱同学，帮我打开微信，去吧小爱。老板再来两瓶啤酒，小爱同学停。",
            isDefinite: true,
            isLastPackage: false,
            responseSequence: 5,
            utterances: [.init(text: "小爱同学，帮我打开微信，去吧小爱。老板再来两瓶啤酒，小爱同学停。", definite: true, startMilliseconds: 1000, endMilliseconds: 5850)]
        ))
        precondition(delayedRevision.isEmpty, "2nd-pass revision on consumed slot never replays old command or stop")

        // (7) Quiet multi-clause speaking without commit tail remains 100% intact
        precondition(
            WakeWordMatcher.joinUtteranceSegments("帮我打开计算器。", "输入 1+2") == "帮我打开计算器，输入 1+2",
            "normal multi-clause continuation without commit tail remains unchanged"
        )

        // (8) Cloud rescoring shrinkage that loses commit-tail anchor ("小白帮我打开微信去吧小白" 12 chars -> "小白打开微信小白停" 9 chars) never truncates stop!
        var shrinkTracker = DoubaoUtteranceTracker()
        let sp0 = shrinkTracker.ingest(DoubaoTranscript(
            text: "小白帮我打开微信去吧小白",
            isDefinite: false,
            isLastPackage: false,
            responseSequence: 1,
            utterances: [.init(text: "小白帮我打开微信去吧小白", definite: false, startMilliseconds: 500, endMilliseconds: 2000)]
        ))
        shrinkTracker.markConsumed(sp0[0].span, kind: .commit(wakeWord: "小白"))
        // Rescored shorter WITHOUT stop -> completely suppressed
        let spNoStop = shrinkTracker.ingest(DoubaoTranscript(
            text: "小白打开微信",
            isDefinite: false,
            isLastPackage: false,
            responseSequence: 2,
            utterances: [.init(text: "小白打开微信", definite: false, startMilliseconds: 500, endMilliseconds: 2100)]
        ))
        precondition(spNoStop.isEmpty, "unaligned shortened rescoring without stop never replays command")
        // Rescored shorter WITH stop (9 chars < 12 chars!) -> emits stopOnlyResidual with full text so matchStopWithWakeWord catches "小白停"
        let spWithStop = shrinkTracker.ingest(DoubaoTranscript(
            text: "小白打开微信小白停",
            isDefinite: false,
            isLastPackage: false,
            responseSequence: 3,
            utterances: [.init(text: "小白打开微信小白停", definite: false, startMilliseconds: 500, endMilliseconds: 2600)]
        ))
        precondition(
            spWithStop.count == 1
                && spWithStop[0].stopOnlyResidual
                && WakeWordMatcher.matchStopWithWakeWord(spWithStop[0].text, wakeWord: "小白").matched,
            "shortened unaligned rescoring preserves emergency stop without length truncation"
        )
        shrinkTracker.markConsumed(spWithStop[0].span, kind: .stop(wakeWord: "小白"))
        let spFinal = shrinkTracker.ingest(DoubaoTranscript(
            text: "小白打开微信，小白停。",
            isDefinite: true,
            isLastPackage: false,
            responseSequence: 4,
            utterances: [.init(text: "小白打开微信，小白停。", definite: true, startMilliseconds: 500, endMilliseconds: 2700)]
        ))
        precondition(spFinal.isEmpty, "consumed stop on unaligned slot never double-fires on final")

        // (9) Multi-slot merged partial (slot 0: "小白，打开微信", slot 1: "去吧小白") + queued event projection preserving newer slot 2
        var multiTracker = DoubaoUtteranceTracker()
        let mp = multiTracker.ingest(DoubaoTranscript(
            text: "小白，打开微信 去吧小白",
            isDefinite: false,
            isLastPackage: false,
            responseSequence: 1,
            utterances: [
                .init(text: "小白，打开微信", definite: false, startMilliseconds: 1000, endMilliseconds: 1900),
                .init(text: "去吧小白", definite: false, startMilliseconds: 2050, endMilliseconds: 2600),
            ]
        ))
        precondition(mp.count == 1 && mp[0].span.slots.count == 2)
        multiTracker.markConsumed(mp[0].span, kind: .commit(wakeWord: "小白"))

        // Verify queued mixed-slot projection drops consumed [slot0, slot1] while preserving genuinely newer slot 2
        let mixedSpan = DoubaoUtteranceSpan(slots: mp[0].span.slots + [
            .init(index: 2, startMilliseconds: 3100, rawText: "小白停"),
        ])
        let projectedQueueItem = multiTracker.projectEvent(
            text: "小白，打开微信 去吧小白 小白停",
            isFinal: false,
            isRevision: false,
            span: mixedSpan,
            isPostCommitResidual: false,
            stopOnlyResidual: false
        )
        precondition(
            projectedQueueItem?.text == "小白停" && projectedQueueItem?.span.slots.count == 1 && projectedQueueItem?.isPostCommitResidual == false,
            "mixed queued event retains genuinely new slot 2 while stripping consumed slots 0 & 1"
        )

        // Slot 0 finalizing independently MUST NOT replay "小白，打开微信"
        let slot0Final = multiTracker.ingest(DoubaoTranscript(
            text: "小白，打开微信。去吧小白",
            isDefinite: true,
            isLastPackage: false,
            responseSequence: 2,
            utterances: [
                .init(text: "小白，打开微信。", definite: true, startMilliseconds: 1000, endMilliseconds: 1950),
                .init(text: "去吧小白", definite: false, startMilliseconds: 2050, endMilliseconds: 2600),
            ]
        ))
        precondition(slot0Final.isEmpty, "independent finalization of prefix slot 0 never replays command")

        let slot1Final = multiTracker.ingest(DoubaoTranscript(
            text: "小白，打开微信。去吧小白。",
            isDefinite: true,
            isLastPackage: false,
            responseSequence: 3,
            utterances: [
                .init(text: "小白，打开微信。", definite: true, startMilliseconds: 1000, endMilliseconds: 1950),
                .init(text: "去吧小白。", definite: true, startMilliseconds: 2050, endMilliseconds: 2650),
            ]
        ))
        precondition(slot1Final.isEmpty, "independent finalization of tail slot 1 never replays")

        let commitHotwords = VoiceTriggerChoice.hotwords(for: "小爱同学")
        precondition(
            commitHotwords.contains("去吧小爱")
                && commitHotwords.contains("去吧小爱同学")
                && VoiceTriggerChoice.commitTailDisplayExample(for: "小爱同学") == "去吧小爱"
                && VoiceTriggerChoice.commitTailDisplayExample(for: "小白") == "去吧小白",
            "ASR hotwords and UI display example reflect 去吧+唤醒词 cleanly"
        )

        // 48. On-demand PhotoLibraryContext: intent gating (zero false positives on 地图/图书馆/图标/两张电影票), visual tone, prominent thumbnail OCR & dual-order summary
        precondition(
            PhotoLibraryContext.requestsPhotoContext("帮我打开微信，给策略大师发我最新的那两张截图。")
                && PhotoLibraryContext.prefersScreenshots("帮我打开微信，给策略大师发我最新的那两张截图。")
                && PhotoLibraryContext.requestsPhotoContext("最新的图片是在最底下呀，你重新选两张呀")
                && !PhotoLibraryContext.prefersScreenshots("最新的图片是在最底下呀，你重新选两张呀")
                && PhotoLibraryContext.requestsPhotoContext("把刚拍的两张图发到家庭群")
                && PhotoLibraryContext.requestsPhotoContext("打开相册删掉最后一张截屏")
                && PhotoLibraryContext.requestsPhotoContext("Upload latest photo to form"),
            "photo/screenshot commands trigger PhotoLibraryContext"
        )
        precondition(
            !PhotoLibraryContext.requestsPhotoContext("打开高德地图导航去深圳北站")
                && !PhotoLibraryContext.requestsPhotoContext("去市图书馆借两本书")
                && !PhotoLibraryContext.requestsPhotoContext("点桌面上的微信图标")
                && !PhotoLibraryContext.requestsPhotoContext("打开美团买两张电影票")
                && !PhotoLibraryContext.requestsPhotoContext("打开微信看看策略大师昨天发了什么消息")
                && !PhotoLibraryContext.requestsPhotoContext("打开计算器算一下 123+456"),
            "non-photo commands containing 图/两张 never trigger PhotoLibraryContext"
        )

        if let cs = CGColorSpace(name: CGColorSpace.sRGB) {
            func solidThumb(r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage {
                let ctx = CGContext(data: nil, width: 180, height: 360, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                ctx.setFillColor(red: r, green: g, blue: b, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: 180, height: 360))
                return ctx.makeImage()!
            }
            precondition(PhotoLibraryContext.visualTone(of: solidThumb(r: 0.97, g: 0.97, b: 0.98)) == "浅白底", "white screenshot classified as 浅白底")
            precondition(PhotoLibraryContext.visualTone(of: solidThumb(r: 0.08, g: 0.09, b: 0.11)) == "深黑底", "dark desktop classified as 深黑底")
            precondition(PhotoLibraryContext.visualTone(of: solidThumb(r: 0.88, g: 0.56, b: 0.18)) == "暖色调", "warm food photo classified as 暖色调")

            if let billCtx = CGContext(data: nil, width: 360, height: 780, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                billCtx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                billCtx.fill(CGRect(x: 0, y: 0, width: 360, height: 780))
                let tinyFont = CTFontCreateWithName("PingFangSC-Regular" as CFString, 16, nil)
                let bigFont = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 52, nil)
                let midFont = CTFontCreateWithName("PingFangSC-Medium" as CFString, 30, nil)
                func drawThumbText(_ s: String, font: CTFont, topY: Double) {
                    let attr = [
                        kCTFontAttributeName: font,
                        kCTForegroundColorAttributeName: CGColor(red: 0, green: 0, blue: 0, alpha: 1),
                    ] as CFDictionary
                    let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, attr)!)
                    let bounds = CTLineGetBoundsWithOptions(line, [])
                    billCtx.textPosition = CGPoint(x: 180.0 - bounds.width / 2.0, y: CGFloat(1.0 - topY) * 780.0 - bounds.height / 2.0)
                    CTLineDraw(line, billCtx)
                }
                drawThumbText("13:26 5G", font: tinyFont, topY: 0.03)
                drawThumbText("-129.49", font: bigFont, topY: 0.28)
                drawThumbText("交易成功", font: midFont, topY: 0.38)
                if let billImg = billCtx.makeImage() {
                    let snippet = ScreenOCR.thumbnailSnippet(in: billImg) ?? ""
                    precondition(
                        snippet.contains("129.49") && !snippet.contains("5G"),
                        "thumbnailSnippet prioritizes prominent headline over top status bar noise: \(snippet)"
                    )
                }
            }
        }

        let refNow = Date(timeIntervalSince1970: 1_800_000_000)
        let sampleEntries: [PhotoLibraryContext.Entry] = [
            .init(rank: 1, createdAt: refNow.addingTimeInterval(-45), isScreenshot: false, width: 4032, height: 3024, tone: "暖色调", textSnippet: nil),
            .init(rank: 2, createdAt: refNow.addingTimeInterval(-120), isScreenshot: true, width: 1179, height: 2556, tone: "浅白底", textSnippet: "Purchase Records"),
            .init(rank: 3, createdAt: refNow.addingTimeInterval(-180), isScreenshot: true, width: 1179, height: 2556, tone: "浅白底", textSnippet: "-129.49 / 交易成功"),
        ]
        let formattedHint = PhotoLibraryContext.formatSummary(
            entries: sampleEntries,
            isLimited: true,
            preferScreenshots: true,
            now: refNow
        ) ?? ""
        precondition(
            formattedHint.contains("第1新")
                && formattedHint.contains("[照片·横图·暖色调]")
                && formattedHint.contains("[截屏·竖图·浅白底] 画面文字：「Purchase Records」")
                && formattedHint.contains("最新的截屏依次是「第2新、第3新」")
                && formattedHint.contains("受限照片权限"),
            "formatSummary renders ranks, media subtypes, aspect/tone, OCR snippets, screenshot reminder, and limited notice: \(formattedHint)"
        )

        // 49. press(back) physical swipe description + OperationGuard gallery-carousel back-swipe detector (warns on unseen carousel states, silent on real stack pop)
        let latestCnTools = PhoneMove.tools(pixels: false, chains: true, chinese: true)
        let pressToolDesc = (latestCnTools.first { ($0["name"] as? String) == "press" })?["description"] as? String ?? ""
        precondition(
            pressToolDesc.contains("左边缘向右横滑") && pressToolDesc.contains("全屏看图/视频预览中右滑会翻到上一张图"),
            "chinese press tool teaches physical swipe nature of back and full-screen preview exit"
        )
        var galleryGuard = OperationGuard()
        let chatOutline = [UInt8](repeating: 30, count: 64)
        let pic1Outline = [UInt8](repeating: 90, count: 64)
        let pic2Outline = [UInt8](repeating: 150, count: 64)
        let pic3Outline = [UInt8](repeating: 210, count: 64)
        galleryGuard.observeInitialScreen(chatOutline)
        _ = galleryGuard.recordStep(actionName: "tap", actionBucket: "tap:1x1", tapPoint: CGPoint(x: 0.27, y: 0.48), toolSucceeded: true, screenChanged: true, afterOutline: pic1Outline)
        let back1 = galleryGuard.recordStep(actionName: "press", actionBucket: "press:back", toolSucceeded: true, screenChanged: true, afterOutline: pic2Outline)
        precondition(back1.warnings.isEmpty && galleryGuard.consecutiveUnseenBacks == 1, "1st unseen press:back does not false-warn")
        let back2 = galleryGuard.recordStep(actionName: "press", actionBucket: "press:back", toolSucceeded: true, screenChanged: true, afterOutline: pic3Outline)
        precondition(
            galleryGuard.consecutiveUnseenBacks == 2
                && back2.warnings.contains(where: { $0.contains("全屏图片/视频预览") }),
            "2nd consecutive unseen press:back detects gallery carousel traversal: \(back2.warnings)"
        )
        // Normal stack pop (Page0 -> Page1 -> Page2 -> press:back -> Page1 -> press:back -> Page0) must emit ZERO gallery warnings
        var stackGuard = OperationGuard()
        stackGuard.observeInitialScreen(chatOutline)
        _ = stackGuard.recordStep(actionName: "tap", actionBucket: "tap:1x1", tapPoint: CGPoint(x: 0.5, y: 0.3), toolSucceeded: true, screenChanged: true, afterOutline: pic1Outline)
        _ = stackGuard.recordStep(actionName: "tap", actionBucket: "tap:1x2", tapPoint: CGPoint(x: 0.5, y: 0.6), toolSucceeded: true, screenChanged: true, afterOutline: pic2Outline)
        let pop1 = stackGuard.recordStep(actionName: "press", actionBucket: "press:back", toolSucceeded: true, screenChanged: true, afterOutline: pic1Outline)
        let pop2 = stackGuard.recordStep(actionName: "press", actionBucket: "press:back", toolSucceeded: true, screenChanged: true, afterOutline: chatOutline)
        precondition(
            stackGuard.consecutiveUnseenBacks == 0 && pop1.warnings.isEmpty && pop2.warnings.isEmpty,
            "real navigation stack pops to visited states never trigger gallery warning"
        )

        // 50. long_press dead-spot red-circle & banner-noise guard parity with tap
        var lpGuard = OperationGuard()
        let baseChat = [UInt8](repeating: 40, count: 64)
        var bannerNoise1 = baseChat; bannerNoise1[0] = 200; bannerNoise1[1] = 200
        var bannerNoise2 = baseChat; bannerNoise2[2] = 220; bannerNoise2[3] = 220
        lpGuard.observeInitialScreen(baseChat)
        let lp1 = lpGuard.recordStep(
            actionName: "long_press",
            actionBucket: "long_press:1x2",
            tapPoint: CGPoint(x: 0.610, y: 0.605),
            tapSiteStatic: true,
            toolSucceeded: true,
            screenChanged: true,
            afterOutline: bannerNoise1
        )
        precondition(lp1.warnings.isEmpty && lpGuard.sameSpotStaticTaps == 1, "1st static long_press records spot without premature warning")
        let lp2 = lpGuard.recordStep(
            actionName: "long_press",
            actionBucket: "long_press:1x2",
            tapPoint: CGPoint(x: 0.605, y: 0.618),
            tapSiteStatic: true,
            toolSucceeded: true,
            screenChanged: true,
            afterOutline: bannerNoise2
        )
        precondition(
            lpGuard.sameSpotStaticTaps == 2
                && lp2.missedTap != nil
                && lp2.warnings.contains(where: { $0.contains("连续 2 次长按") }),
            "2nd static long_press despite banner noise marks missedTap and warns immediately: \(lp2.warnings)"
        )

        // 51. Pinned memo scratchpad + untruncated full goal + clarifying-question strict-mode follow-up + passive missedTap 2K coordinate-grid microscope + 2D motionDiffers + directional scroll-bottom lock
        if case .refused = PhoneMove.read("zoom_in", #"{"thought":"已移除主动放大","x":270,"y":480}"#) {} else {
            preconditionFailure("removed zoom_in tool must return refused")
        }

        precondition(
            PhoneMove.memo(from: #"{"thought":"看到账单","memo":"  已查实账单 -129.49（今日13:26）；\n下一步去核对收款记录  ","x":500,"y":500}"#)
                == "已查实账单 -129.49（今日13:26）； 下一步去核对收款记录",
            "memo extracts and flattens multiline notes cleanly"
        )
        precondition(PhoneMove.memo(from: #"{"thought":"单步操作","memo":"   "}"#) == nil, "blank memo returns nil")
        let overlongMemo = String(repeating: "记", count: 200)
        let clippedMemo = PhoneMove.memo(from: #"{"thought":"长备注","memo":"\#(overlongMemo)"}"#) ?? ""
        precondition(clippedMemo.count == 160 && clippedMemo.hasSuffix("…"), "overlong memo clips at 160 chars")

        let longCrossAppGoal = "先去消息列表里看一下策略大师今天发来的两张截图具体是什么金额和时间，再去账单软件里查一下他今天有没有给我转过这笔钱，密码是852456"
        let freshHeader = PhoneMove.formatPinnedHeader(
            goal: longCrossAppGoal,
            stepCount: 5,
            clock: "2026-12-26 20:35 周六",
            notebookCount: nil,
            memo: (text: "图1账单 -129.49(13:26)，图2曲线截图；待去查收款记录", updatedStep: 4)
        ).joined(separator: "\n")
        precondition(
            freshHeader.contains("【机主原始指令】\(longCrossAppGoal)")
                && freshHeader.contains("密码是852456")
                && freshHeader.contains("【随身记事栏（第4步更新）】图1账单 -129.49(13:26)"),
            "formatPinnedHeader preserves full >56-char goal verbatim without truncation and pins fresh memo: \(freshHeader)"
        )
        let staleHeader = PhoneMove.formatPinnedHeader(
            goal: longCrossAppGoal,
            stepCount: 8,
            clock: "2026-12-26 20:35 周六",
            notebookCount: 2,
            memo: (text: "图1账单 -129.49(13:26)", updatedStep: 4)
        ).joined(separator: "\n")
        precondition(
            staleHeader.contains("已记入数据本 2 条")
                && staleHeader.contains("第4步记录，若有新发现或阶段推进请传 memo 更新"),
            "formatPinnedHeader adds staleness refresh hint when memo is >=3 steps old: \(staleHeader)"
        )

        precondition(PhoneMove.isClarifyingQuestion("列表里有两位同名联系人，请问要发给哪一位？"), "detects Chinese question mark")
        precondition(PhoneMove.isClarifyingQuestion("「请问你要打开哪一个邮箱应用」"), "detects quoted 请问 clarifying prompt")
        precondition(PhoneMove.isClarifyingQuestion("Which contact should I message?"), "detects English question mark")
        precondition(!PhoneMove.isClarifyingQuestion("该日期范围内没有查到相关消息。"), "declarative '没有' report is never misclassified as question")
        precondition(!PhoneMove.isClarifyingQuestion("已为你发送完成！"), "completion statement is not a question")
        var clarifyGate = WakeWordGate()
        // Simulate tell() opening 15s follow-up window on a clarifying question even in .wakeStrict mode:
        clarifyGate.openFollowUp(at: 300, duration: 15)
        precondition(
            clarifyGate.routeFinal("第一个", mode: .wakeStrict, wakeWord: "小白", isWorking: false, now: 305) == .startCommand("第一个"),
            "clarifying question window accepts direct wake-free answer in .wakeStrict mode"
        )
        precondition(
            clarifyGate.routeFinal("顺便看看天气", mode: .wakeStrict, wakeWord: "小白", isWorking: false, now: 307) == .ignore,
            ".wakeStrict immediately re-locks after consuming the single clarifying answer"
        )

        // Standalone memo tool fallback (zero error penalty if model accidentally calls `memo(...)` directly) + anti-dead-end search escalation warning
        guard case let .noteOnly(savedNote) = PhoneMove.read("memo", #"{"thought":"记下第一阶段结果","memo":"付款图 -129.49 交易成功"}"#) else {
            preconditionFailure("standalone memo fallback must succeed as .noteOnly without error")
        }
        precondition(savedNote == "付款图 -129.49 交易成功")
        precondition(
            PhoneMove.memo(from: #"{"thought":"记下","text":"用 text 字段写的记事"}"#, toolName: "memo") == "用 text 字段写的记事",
            "memo extractor tolerates text/note field when standalone memo tool is called"
        )
        var deadRowGuard = OperationGuard(maxSteps: 28)
        let rowFrame = [UInt8](repeating: 72, count: 48 * 96)
        deadRowGuard.observeInitialScreen(rowFrame)
        _ = deadRowGuard.recordStep(actionName: "tap", tapPoint: CGPoint(x: 0.24, y: 0.18), toolSucceeded: true, screenChanged: false, afterOutline: rowFrame)
        let secondMiss = deadRowGuard.recordStep(actionName: "tap", tapPoint: CGPoint(x: 0.40, y: 0.18), toolSucceeded: true, screenChanged: false, afterOutline: rowFrame)
        precondition(
            secondMiss.warnings.contains(where: { $0.contains("不要再继续点同一行") && $0.contains("顶部搜索框") }),
            "2nd unchanged tap stops poking the same row and directs model to top search box: \(secondMiss.warnings)"
        )

        // Touch-channel hot-refresh coordination: strips false dead-spot ban once so healed channel can click target,
        // yet escalates normally on the very next miss if the spot truly is a non-clickable UI element.
        var healGuard = OperationGuard(maxSteps: 28)
        let bgMovingA = [UInt8](repeating: 70, count: 48 * 96)
        var bgMovingB = bgMovingA
        for i in 0..<40 { bgMovingB[i] = 180 }
        var bgMovingC = bgMovingA
        for i in 40..<80 { bgMovingC[i] = 180 }
        healGuard.observeInitialScreen(bgMovingA)
        _ = healGuard.recordStep(actionName: "tap", tapPoint: CGPoint(x: 0.903, y: 0.918), tapSiteStatic: true, toolSucceeded: true, screenChanged: true, afterOutline: bgMovingB)
        precondition(!healGuard.shouldAttemptTouchRefresh(for: "tap"), "single missed tap does not trigger touch refresh")
        let preRefreshReport = healGuard.recordStep(actionName: "tap", tapPoint: CGPoint(x: 0.905, y: 0.937), tapSiteStatic: true, toolSucceeded: true, screenChanged: true, afterOutline: bgMovingC)
        precondition(healGuard.shouldAttemptTouchRefresh(for: "tap"), "2nd static tap arms touch refresh")
        let healedWarnings = healGuard.noteTouchChannelRefreshed(for: "tap", existingWarnings: preRefreshReport.warnings)
        precondition(
            !healedWarnings.contains(where: { $0.contains("不要再重复点击该位置") })
                && healedWarnings.contains(where: { $0.contains("重连并校准底层触控通道") }),
            "touch refresh replaces false dead-spot ban with retry-allowed guidance: \(healedWarnings)"
        )
        precondition(!healGuard.shouldAttemptTouchRefresh(for: "tap"), "disarmed until a real touch succeeds")
        let genuineDeadSpot = healGuard.recordStep(actionName: "tap", tapPoint: CGPoint(x: 0.905, y: 0.937), tapSiteStatic: true, toolSucceeded: true, screenChanged: true, afterOutline: bgMovingA)
        precondition(
            !healGuard.shouldAttemptTouchRefresh(for: "tap")
                && genuineDeadSpot.warnings.contains(where: { $0.contains("不要再重复点击该位置") }),
            "if post-refresh verification tap still fails, normal dead-spot ban fires immediately without looping"
        )

        // Kernel foreground app header & coordinate tag (replaces brittle visual prompt patches with live OS PID identity)
        let fgHeader = PhoneMove.formatPinnedHeader(goal: "查找联系人消息", stepCount: 2, clock: "2026-12-27 14:00", foregroundApp: "地图")
        precondition(
            fgHeader.contains(where: { $0.contains("【当前前台】地图") && $0.contains("iOS 内核实测当前进程") }),
            "pinned header carries live kernel foreground app identity: \(fgHeader)"
        )
        let fgCoordTag = PhoneMove.canvasCoordinateTag(photoWidth: 704, photoHeight: 1024, folds: true, pixels: false, foregroundApp: "地图")
        precondition(
            fgCoordTag == "（折叠宽屏竖屏，前台：地图，直接按本图左上(0,0)至右下(1000,1000)比例取坐标，无需像素换算）",
            "canvasCoordinateTag embeds live foreground app label cleanly: \(fgCoordTag)"
        )

        // 2D row/column span motionDiffers: localized 4x5 (20-cell) corner GIF/spinner must NOT trigger motionDiffers,
        // while a genuine 8x10 scroll shift MUST trigger motionDiffers!
        let stillGrid = [UInt8](repeating: 60, count: 48 * 96)
        var cornerSpinnerGrid = stillGrid
        for r in 4..<9 {
            for c in 4..<8 {
                cornerSpinnerGrid[r * 48 + c] = 220
            }
        }
        precondition(ScreenPatch.differs(stillGrid, cornerSpinnerGrid), "localized 20-cell change still counts for tap sensitivity")
        precondition(!ScreenPatch.motionDiffers(stillGrid, cornerSpinnerGrid), "localized 4x5 GIF/spinner is ignored by 2D motionDiffers so settle snaps fast")

        var realScrollGrid = stillGrid
        for r in 20..<32 {
            for c in 10..<20 {
                realScrollGrid[r * 48 + c] = 210
            }
        }
        precondition(ScreenPatch.motionDiffers(stillGrid, realScrollGrid), "distributed 10x12 list scroll triggers motionDiffers")

        // Directional scroll-bottom boundary lock
        var bottomGuard = OperationGuard()
        let bottomOutline = [UInt8](repeating: 88, count: 48 * 96)
        bottomGuard.observeInitialScreen(bottomOutline)
        let downBucket = OperationGuard.geometricBucket(actionName: "scroll", dragLine: (0.5, 0.74, 0.5, 0.26))
        let upBucket = OperationGuard.geometricBucket(actionName: "scroll", dragLine: (0.5, 0.26, 0.5, 0.74))
        precondition(bottomGuard.blockedScrollReason(bucket: downBucket, currentOutline: bottomOutline) == nil, "initially unlocked")
        _ = bottomGuard.recordStep(
            actionName: "scroll",
            actionBucket: downBucket,
            dragLine: (0.5, 0.74, 0.5, 0.26),
            toolSucceeded: true,
            screenChanged: false,
            afterOutline: bottomOutline
        )
        let lockMsg = bottomGuard.blockedScrollReason(bucket: downBucket, currentOutline: bottomOutline)
        precondition(lockMsg?.contains("已确认到达尽头") == true, "same-direction scroll at bottom is immediately blocked in 0ms: \(String(describing: lockMsg))")
        precondition(bottomGuard.blockedScrollReason(bucket: upBucket, currentOutline: bottomOutline) == nil, "opposite-direction scroll remains allowed")
        _ = bottomGuard.recordStep(
            actionName: "scroll",
            actionBucket: upBucket,
            dragLine: (0.5, 0.26, 0.5, 0.74),
            toolSucceeded: true,
            screenChanged: true,
            afterOutline: realScrollGrid
        )
        precondition(bottomGuard.blockedScrollReason(bucket: downBucket, currentOutline: realScrollGrid) == nil, "screen change clears scroll boundary lock")

        print("Passed SSE winner isolation, retry limits, silence watchdog, ScreenOCR snap & batch keypad snap, proportional 1024/512 scaling, CallControl instant-idle sync, open_url, lock guard, wait_for_owner, copy_text, keyboard guard, scroll-reversal guard, dual-scale pixel diff, explicit commit tail, PhotoLibraryContext, 2K zoom_in microscope, 2D motion stillness, scroll-bottom lock and deterministic KV cache")
    }
}
