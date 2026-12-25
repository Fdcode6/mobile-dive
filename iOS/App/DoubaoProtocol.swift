import CoreFoundation
import Foundation
import zlib

/// 豆包语音 v3 协议（流式 ASR + 语音合成 TTS 2.0）与中文回声匹配工具。
/// 纯 Foundation + zlib，无 UI / WebRTC 依赖，可直接在 macOS 上离线单测。
enum DoubaoProtocolError: LocalizedError, Equatable {
    case malformedFrame(String)
    case serverError(code: UInt32, message: String)
    case compressionFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .malformedFrame(let detail):
            return "豆包语音协议错误：\(detail)"
        case .serverError(let code, let message):
            return "豆包语音服务错误 \(code)：\(message)"
        case .compressionFailed(let code):
            return "音频压缩处理失败（\(code)）"
        }
    }
}

struct DoubaoTranscript: Equatable, Sendable {
    struct Utterance: Equatable, Sendable {
        let text: String
        let definite: Bool
        let startMilliseconds: Int?
        let endMilliseconds: Int?
    }

    let text: String
    let isDefinite: Bool
    let isLastPackage: Bool
    let responseSequence: Int32?
    let utterances: [Utterance]
}

/// 将 `bigmodel_async` 累积返回的 `utterances` 转换为逐句的 partial / final 文本。
/// 采用「单调序号游标 + 起始时间戳水位」严格去重：即便云端 `enable_nonstream` 二次精修微调了历史旧句的
/// 标点或 `end_time`，也绝对不会重放已经执行过的旧指令。
struct DoubaoUtteranceTracker: Sendable {
    private var committedCount = 0
    private var maxCommittedEndMs = -1
    private var committedStartTimes = Set<Int>()
    private var fallbackCommitted = Set<String>()
    private var lastPartial = ""
    private var lastCommittedKey = ""

    mutating func reset() {
        committedCount = 0
        maxCommittedEndMs = -1
        committedStartTimes.removeAll()
        fallbackCommitted.removeAll()
        lastPartial = ""
        lastCommittedKey = ""
    }

    private static func normalizedKey(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// 返回按顺序产生的新事件（通常 0~1 条）。
    /// 当 `enable_nonstream` 二遍大模型对刚刚定稿的最新一句做了字词级纠错（例如把同音汉字修正回英文 `Telegram`）时，
    /// 发出 `isRevision: true`，供尚未开干的本地句尾缓冲窗原地无感替换；历史旧句或纯标点微调仍严格忽略。
    mutating func ingest(_ transcript: DoubaoTranscript) -> [(text: String, isFinal: Bool, isRevision: Bool)] {
        if transcript.utterances.isEmpty {
            let trimmed = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return [] }
            if transcript.isDefinite || transcript.isLastPackage {
                let norm = Self.normalizedKey(trimmed)
                let key = "fallback:\(norm)"
                lastPartial = ""
                if !norm.isEmpty && fallbackCommitted.insert(key).inserted {
                    lastCommittedKey = norm
                    return [(trimmed, true, false)]
                }
                return []
            }
            if trimmed != lastPartial {
                lastPartial = trimmed
                return [(trimmed, false, false)]
            }
            return []
        }

        var events = [(text: String, isFinal: Bool, isRevision: Bool)]()
        var pendingParts = [String]()
        let totalUtterances = transcript.utterances.count
        for (index, utt) in transcript.utterances.enumerated() {
            let trimmed = utt.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if utt.definite {
                if index < committedCount {
                    // 若恰为最新刚提交的一句（后面尚无新句），且云端二遍识别实质性改了字词（而非仅改标点），发出原地精修事件。
                    if index == committedCount - 1 && index == totalUtterances - 1 {
                        let revKey = Self.normalizedKey(trimmed)
                        if !revKey.isEmpty && revKey != lastCommittedKey {
                            lastCommittedKey = revKey
                            if let endMs = utt.endMilliseconds, endMs > maxCommittedEndMs {
                                maxCommittedEndMs = endMs
                            }
                            events.append((trimmed, true, true))
                        }
                    }
                    continue
                }
                // 起始时间戳落在已提交水位之前的旧句（防止云端合并/拆分旧槽位导致索引漂移重放）。
                if let startMs = utt.startMilliseconds {
                    if committedStartTimes.contains(startMs) { continue }
                    if maxCommittedEndMs >= 0 && startMs < maxCommittedEndMs - 150 { continue }
                }
                committedCount = max(committedCount, index + 1)
                lastCommittedKey = Self.normalizedKey(trimmed)
                if let startMs = utt.startMilliseconds {
                    committedStartTimes.insert(startMs)
                    let endMs = utt.endMilliseconds ?? startMs
                    if endMs > maxCommittedEndMs { maxCommittedEndMs = endMs }
                } else if let endMs = utt.endMilliseconds, endMs > maxCommittedEndMs {
                    maxCommittedEndMs = endMs
                }
                events.append((trimmed, true, false))
            } else {
                // 仅收集尚未定稿的新尾部草稿，跳过落在已提交水位之前的过期非定稿片段。
                if index < committedCount { continue }
                if let startMs = utt.startMilliseconds, maxCommittedEndMs >= 0, startMs < maxCommittedEndMs - 150 {
                    continue
                }
                pendingParts.append(trimmed)
            }
        }
        let partial = pendingParts.joined(separator: " ")
        if !partial.isEmpty && partial != lastPartial {
            lastPartial = partial
            events.append((partial, false, false))
        } else if partial.isEmpty && !events.isEmpty {
            lastPartial = ""
        }
        return events
    }
}

/// 移植自本机 `input/PiPVoiceKeyboardMVP/Shared/VolcASRProtocol.swift`。
enum DoubaoASRProtocol {
    static let defaultEndpoint = URL(string: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async")!
    static let defaultResourceID = "volc.seedasr.sauc.duration"

    private static let protocolVersionHeader: UInt8 = 0x11
    private static let gzipCompression: UInt8 = 0x1
    private static let jsonSerialization: UInt8 = 0x1

    static func makeStartFrame(
        requestID: String,
        sequence: Int32 = 1,
        endWindowMs: Int = 1400,
        forceToSpeechMs: Int = 1000,
        hotwords: [String] = []
    ) throws -> Data {
        var requestBody: [String: Any] = [
            "model_name": "bigmodel",
            "enable_nonstream": true,
            "enable_itn": true,
            "enable_punc": true,
            "enable_accelerate_text": false,
            "show_utterances": true,
            "result_type": "full",
            "end_window_size": endWindowMs,
            "force_to_speech_time": forceToSpeechMs,
        ]
        let cleanHotwords = hotwords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !cleanHotwords.isEmpty {
            let contextObj: [String: Any] = [
                "context_type": "dialog_ctx",
                "context_data": [
                    ["text": "iPhone 手机语音助手中英混说指令：打开和操作各类英文或中英文 App 应用，遇到英文软件名或英文单词发音请直接输出英文原词，不要音译成生僻汉字。"],
                ],
                "hotwords": cleanHotwords.prefix(120).map { ["word": $0] },
            ]
            if let contextData = try? JSONSerialization.data(withJSONObject: contextObj),
               let contextStr = String(data: contextData, encoding: .utf8) {
                requestBody["corpus"] = ["context": contextStr]
            }
        }
        let payload: [String: Any] = [
            "user": [
                "uid": "mobile-dive-\(requestID)",
                "platform": "iOS",
                "sdk_version": "MobileDive",
            ],
            "audio": [
                "format": "pcm",
                "codec": "raw",
                "rate": 16_000,
                "bits": 16,
                "channel": 1,
            ],
            "request": requestBody,
        ]
        let json = try JSONSerialization.data(withJSONObject: payload, options: [])
        return try makeFrame(
            messageType: 0x1,
            flags: 0x1,
            serialization: jsonSerialization,
            compression: gzipCompression,
            sequence: sequence,
            payload: json
        )
    }

    static func makeAudioFrame(audio: Data, sequence: Int32, isFinal: Bool) throws -> Data {
        let finalSequence = isFinal ? -abs(sequence) : abs(sequence)
        return try makeFrame(
            messageType: 0x2,
            flags: isFinal ? 0x3 : 0x1,
            serialization: 0,
            compression: gzipCompression,
            sequence: finalSequence,
            payload: audio
        )
    }

    static func parseServerFrame(_ frame: Data) throws -> DoubaoTranscript? {
        guard frame.count >= 4 else {
            throw DoubaoProtocolError.malformedFrame("服务端帧过短")
        }
        let bytes = [UInt8](frame)
        let headerSize = Int(bytes[0] & 0x0F) * 4
        guard headerSize >= 4, frame.count >= headerSize else {
            throw DoubaoProtocolError.malformedFrame("无效帧头")
        }
        switch bytes[1] >> 4 {
        case 0x9:
            return try parseTranscript(
                frame,
                headerSize: headerSize,
                flags: bytes[1] & 0x0F,
                serialization: bytes[2] >> 4,
                compression: bytes[2] & 0x0F
            )
        case 0xF:
            throw try parseServerError(frame, headerSize: headerSize)
        default:
            return nil
        }
    }

    private static func makeFrame(
        messageType: UInt8,
        flags: UInt8,
        serialization: UInt8,
        compression: UInt8,
        sequence: Int32,
        payload: Data
    ) throws -> Data {
        let encoded = compression == gzipCompression ? try DoubaoGzip.compress(payload) : payload
        var frame = Data([
            protocolVersionHeader,
            (messageType << 4) | flags,
            (serialization << 4) | compression,
            0,
        ])
        frame.doubaoAppendInt32(sequence)
        frame.doubaoAppendUInt32(UInt32(encoded.count))
        frame.append(encoded)
        return frame
    }

    private static func parseTranscript(
        _ frame: Data,
        headerSize: Int,
        flags: UInt8,
        serialization: UInt8,
        compression: UInt8
    ) throws -> DoubaoTranscript? {
        var offset = headerSize
        let hasSequence = flags & 0x1 != 0
        let isLastPackage = flags & 0x2 != 0
        let hasEvent = flags & 0x4 != 0
        var sequence: Int32?
        if hasSequence {
            guard frame.count >= offset + 4 else {
                throw DoubaoProtocolError.malformedFrame("缺少响应序号")
            }
            sequence = frame.doubaoReadInt32(at: offset)
            offset += 4
        }
        if hasEvent { offset += 4 }
        guard frame.count >= offset + 4 else {
            throw DoubaoProtocolError.malformedFrame("缺少结果长度")
        }
        let payloadSize = Int(frame.doubaoReadUInt32(at: offset))
        offset += 4
        guard frame.count >= offset + payloadSize else {
            throw DoubaoProtocolError.malformedFrame("结果载荷不完整")
        }
        guard serialization == jsonSerialization else { return nil }
        guard compression == 0 || compression == gzipCompression else {
            throw DoubaoProtocolError.malformedFrame("未知压缩方式")
        }
        let rawPayload = frame.subdata(in: offset ..< offset + payloadSize)
        let payload = compression == gzipCompression ? try DoubaoGzip.decompress(rawPayload) : rawPayload
        guard let json = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            throw DoubaoProtocolError.malformedFrame("结果不是 JSON 对象")
        }
        let result = json["result"]
        let text: String
        if let object = result as? [String: Any] {
            text = object["text"] as? String ?? ""
        } else if let array = result as? [[String: Any]] {
            text = array.compactMap { $0["text"] as? String }.joined()
        } else {
            text = ""
        }
        let objects = (result as? [String: Any]).map { [$0] } ?? (result as? [[String: Any]]) ?? []
        let utterances = objects.flatMap { $0["utterances"] as? [[String: Any]] ?? [] }.map {
            DoubaoTranscript.Utterance(
                text: $0["text"] as? String ?? "",
                definite: isBoolTrue($0["definite"]),
                startMilliseconds: $0["start_time"] == nil ? nil : (nonnegativeInt($0["start_time"]) ?? -1),
                endMilliseconds: nonnegativeInt($0["end_time"])
            )
        }
        return DoubaoTranscript(
            text: text,
            isDefinite: isLastPackage || utterances.contains { $0.definite },
            isLastPackage: isLastPackage,
            responseSequence: sequence,
            utterances: utterances
        )
    }

    private static func parseServerError(_ frame: Data, headerSize: Int) throws -> DoubaoProtocolError {
        guard frame.count >= headerSize + 8 else {
            return .malformedFrame("服务端错误帧不完整")
        }
        let code = frame.doubaoReadUInt32(at: headerSize)
        let size = Int(frame.doubaoReadUInt32(at: headerSize + 4))
        let start = headerSize + 8
        let end = min(frame.count, start + size)
        let message = String(data: frame.subdata(in: start ..< end), encoding: .utf8) ?? "未知服务错误"
        return .serverError(code: code, message: message)
    }

    private static func isBoolTrue(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue
    }

    private static func nonnegativeInt(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue >= 0,
              number.doubleValue < Double(Int.max),
              number.doubleValue == Double(number.intValue) else { return nil }
        return number.intValue
    }
}

/// 豆包语音合成 TTS 2.0 单向 HTTP 流式协议（`/api/v3/tts/unidirectional`）。
enum DoubaoTTSProtocol {
    static let httpEndpoint = URL(string: "https://openspeech.bytedance.com/api/v3/tts/unidirectional")!
    static let defaultResourceID = "seed-tts-2.0"
    static let defaultSpeaker = "zh_female_vv_uranus_bigtts" // Vivi 2.0
    static let sampleRate = 24_000

    enum ChunkEvent: Equatable, Sendable {
        case audio(Data)
        case finished
        case ignored
    }

    static func makeRequestBody(
        text: String,
        speaker: String = defaultSpeaker,
        sampleRate: Int = sampleRate,
        userID: String = "mobile-dive"
    ) throws -> Data {
        let payload: [String: Any] = [
            "user": ["uid": userID],
            "req_params": [
                "text": text,
                "speaker": speaker,
                "audio_params": [
                    "format": "pcm",
                    "sample_rate": sampleRate,
                ],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    /// 解析 `/api/v3/tts/unidirectional` 返回的一行 NDJSON。
    static func parseLine(_ line: String) throws -> ChunkEvent {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let json = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any]
        else { return .ignored }
        let code = (json["code"] as? NSNumber)?.intValue ?? 0
        if code == 20_000_000 { return .finished }
        guard code == 0 else {
            let message = json["message"] as? String ?? "TTS synthesis error"
            throw DoubaoProtocolError.serverError(code: UInt32(max(0, code)), message: message)
        }
        guard let b64 = json["data"] as? String, !b64.isEmpty,
              let pcm = Data(base64Encoded: b64)
        else { return .ignored }
        return .audio(pcm)
    }

    /// Little-endian 16-bit mono PCM → normalized Float32 samples for `AVAudioPlayerNode`.
    static func pcm16ToFloats(_ data: Data) -> [Float] {
        let sampleCount = data.count / 2
        guard sampleCount > 0 else { return [] }
        var out = [Float]()
        out.reserveCapacity(sampleCount)
        data.withUnsafeBytes { raw in
            for i in 0 ..< sampleCount {
                let lo = UInt16(raw[i * 2])
                let hi = UInt16(raw[i * 2 + 1]) << 8
                let sample = Int16(bitPattern: lo | hi)
                out.append(Float(sample) / 32_768.0)
            }
        }
        return out
    }
}

/// 中英文通用的外放回声判定：英文按词重合，中文按字符/二元组重合，避免无空格句失效。
enum DoubaoEcho {
    static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { s in
            (0x4E00 ... 0x9FFF).contains(s.value) || (0x3400 ... 0x4DBF).contains(s.value)
        }
    }

    static func normalized(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// 强打断词：即便外放回声过滤开启，只要出现这些词也优先打断 AI 播报。
    static func isInterrupt(_ text: String) -> Bool {
        let h = normalized(text)
        guard !h.isEmpty, h.count <= 8 else { return false }
        let triggers = ["停", "停下", "停止", "别说", "打住", "闭嘴", "等一下", "等等", "不对", "不是", "算了", "取消"]
        return triggers.contains { h == $0 || (h.count <= 6 && h.contains($0)) }
    }

    static func matches(heard: String, spoken: String) -> Bool {
        if isInterrupt(heard) { return false }
        let h = normalized(heard), s = normalized(spoken)
        guard !h.isEmpty, !s.isEmpty else { return false }
        if containsCJK(heard) || containsCJK(spoken) {
            if h.count <= 1 { return false }
            if h.count <= 3 { return s.contains(h) }
            if s.contains(h) { return true }
            let hBigrams = bigrams(h), sBigrams = Set(bigrams(s))
            guard !hBigrams.isEmpty else { return false }
            let hits = hBigrams.filter(sBigrams.contains).count
            return hits * 2 >= hBigrams.count // ≥ 50% 重合视为外放回声（兼容轻微识别误差）
        }
        let hWords = heard.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let sWords = Set(spoken.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        guard hWords.count >= 2 else { return false }
        return hWords.filter(sWords.contains).count * 4 >= hWords.count * 3
    }

    private static func bigrams(_ text: String) -> [String] {
        let chars = Array(text)
        guard chars.count >= 2 else { return [] }
        return (0 ..< chars.count - 1).map { String([chars[$0], chars[$0 + 1]]) }
    }

    /// 剥离用户抢话时粘连在指令开头的 AI 唤醒/应答外放尾音（例如刚播报「我在听，请说」时用户开口变成「我在听。帮我看一下钉钉」）。
    static func stripLeadingSpokenPrefix(_ heard: String, recentSpoken: [String]) -> String {
        let trimmed = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !recentSpoken.isEmpty else { return trimmed }

        let separators = CharacterSet(charactersIn: "。，,！!？?；;：:、 \t\n")
        var clauses = [String]()
        for phrase in recentSpoken {
            let cleanPhrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
            if (2...12).contains(cleanPhrase.count) {
                clauses.append(cleanPhrase)
            }
            for piece in cleanPhrase.components(separatedBy: separators) {
                let p = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                if (2...8).contains(p.count) {
                    clauses.append(p)
                }
            }
        }
        // 优先匹配更长的前缀，避免只剥半截
        let sortedClauses = Array(Set(clauses)).sorted { $0.count > $1.count }
        guard !sortedClauses.isEmpty else { return trimmed }

        var current = trimmed
        var strippedAny = false
        for _ in 0..<2 {
            var matchedOnce = false
            for clause in sortedClauses where current.hasPrefix(clause) {
                let afterClause = current.dropFirst(clause.count)
                guard let firstNext = afterClause.unicodeScalars.first else { continue }
                let hasSeparator = separators.contains(firstNext)
                // 2 字短词（如“我在”）必须后接明确标点停顿才剥离，绝不误伤“我在钉钉里看下消息”
                guard hasSeparator || clause.count >= 3 else { continue }
                var remainder = String(afterClause)
                while let sc = remainder.unicodeScalars.first, separators.contains(sc) {
                    remainder.unicodeScalars.removeFirst()
                }
                guard remainder.count >= 3 else { continue }
                current = remainder
                strippedAny = true
                matchedOnce = true
                break
            }
            if !matchedOnce { break }
        }
        return strippedAny ? current : trimmed
    }
}

enum DoubaoGzip {
    static func compress(_ input: Data) throws -> Data {
        try transform(
            input,
            initialize: { stream in
                deflateInit2_(
                    stream,
                    Z_DEFAULT_COMPRESSION,
                    Z_DEFLATED,
                    15 + 16,
                    8,
                    Z_DEFAULT_STRATEGY,
                    ZLIB_VERSION,
                    Int32(MemoryLayout<z_stream>.size)
                )
            },
            process: { deflate($0, Z_FINISH) },
            finish: { deflateEnd($0) }
        )
    }

    static func decompress(_ input: Data) throws -> Data {
        try transform(
            input,
            initialize: { stream in
                inflateInit2_(
                    stream,
                    15 + 16,
                    ZLIB_VERSION,
                    Int32(MemoryLayout<z_stream>.size)
                )
            },
            process: { inflate($0, Z_NO_FLUSH) },
            finish: { inflateEnd($0) }
        )
    }

    private static func transform(
        _ input: Data,
        initialize: (UnsafeMutablePointer<z_stream>) -> Int32,
        process: (UnsafeMutablePointer<z_stream>) -> Int32,
        finish: (UnsafeMutablePointer<z_stream>) -> Int32
    ) throws -> Data {
        var stream = z_stream()
        let initialized = initialize(&stream)
        guard initialized == Z_OK else {
            throw DoubaoProtocolError.compressionFailed(initialized)
        }
        defer { _ = finish(&stream) }
        return try input.withUnsafeBytes { source in
            let baseAddress = source.bindMemory(to: Bytef.self).baseAddress
            stream.next_in = UnsafeMutablePointer(mutating: baseAddress)
            stream.avail_in = uInt(input.count)
            var output = Data()
            var status: Int32 = Z_OK
            repeat {
                let bufferSize = 16_384
                var buffer = [UInt8](repeating: 0, count: bufferSize)
                let produced = try buffer.withUnsafeMutableBytes { destination -> Int in
                    stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(bufferSize)
                    status = process(&stream)
                    guard status == Z_OK || status == Z_STREAM_END else {
                        throw DoubaoProtocolError.compressionFailed(status)
                    }
                    return bufferSize - Int(stream.avail_out)
                }
                output.append(contentsOf: buffer.prefix(produced))
            } while status != Z_STREAM_END
            return output
        }
    }
}

private extension Data {
    mutating func doubaoAppendInt32(_ value: Int32) {
        doubaoAppendUInt32(UInt32(bitPattern: value))
    }

    mutating func doubaoAppendUInt32(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    func doubaoReadUInt32(at offset: Int) -> UInt32 {
        let bytes = [UInt8](self[offset ..< offset + 4])
        return (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
    }

    func doubaoReadInt32(at offset: Int) -> Int32 {
        Int32(bitPattern: doubaoReadUInt32(at: offset))
    }
}
