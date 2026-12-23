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

        // 5. Utterance deduplication
        var tracker = DoubaoUtteranceTracker()
        let first = tracker.ingest(parsed)
        precondition(first.count == 2 && first[0].text == "打开微信。" && first[0].isFinal && !first[1].isFinal, "first emit")
        let second = tracker.ingest(parsed)
        precondition(second.isEmpty, "no duplicate emit")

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

        print("Passed Doubao protocol, TTS/ASR, echo, Chinese commands, ChatHistory and setup checks")
    }
}
