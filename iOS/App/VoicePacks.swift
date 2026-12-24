import AVFAudio
import Foundation

/// 内置豆包 Vivi 2.0 预生成语音包类型（0ms 本地瞬时播放，音色与云端播报一致）。
enum VoicePackKind: String, Sendable {
    case wake
    case ack
    case steer
    case stop
    case ready
    case done
}

/// 管理打包在 App 内的 32 条豆包 Vivi 2.0 短语音（随机轮换防重复 + 24kHz Float32 内存解码缓存）。
@MainActor enum VoicePacks {
    struct Clip: Sendable {
        let id: String
        let text: String
    }

    static let catalog: [VoicePackKind: [Clip]] = [
        .wake: [
            Clip(id: "wake_01", text: "在呢，请说"),
            Clip(id: "wake_02", text: "我在，请说"),
            Clip(id: "wake_03", text: "嗯，我在呢"),
            Clip(id: "wake_04", text: "在的，你说"),
            Clip(id: "wake_05", text: "来啦，请说"),
            Clip(id: "wake_06", text: "我在听，请说"),
            Clip(id: "wake_07", text: "嗯，你说吧"),
            Clip(id: "wake_08", text: "在呢，有什么事"),
            Clip(id: "wake_09", text: "听着呢，请说"),
            Clip(id: "wake_10", text: "我在，请讲"),
        ],
        .ack: [
            Clip(id: "ack_01", text: "收到，马上处理"),
            Clip(id: "ack_02", text: "好的，这就去办"),
            Clip(id: "ack_03", text: "明白，马上开始"),
            Clip(id: "ack_04", text: "收到，交给我"),
            Clip(id: "ack_05", text: "好嘞，这就帮你弄"),
            Clip(id: "ack_06", text: "没问题，马上执行"),
            Clip(id: "ack_07", text: "好的，正在帮你处理"),
            Clip(id: "ack_08", text: "收到，这就来"),
            Clip(id: "ack_09", text: "明白，这就去操作"),
            Clip(id: "ack_10", text: "好，马上开始"),
        ],
        .steer: [
            Clip(id: "steer_01", text: "收到，我调整一下"),
            Clip(id: "steer_02", text: "明白，按你说的改"),
            Clip(id: "steer_03", text: "好的，马上调整"),
        ],
        .stop: [
            Clip(id: "stop_01", text: "好，停下了"),
            Clip(id: "stop_02", text: "已停下，等你指令"),
            Clip(id: "stop_03", text: "收到，先停下来了"),
        ],
        .ready: [
            Clip(id: "ready_01", text: "准备好了，叫我就行"),
            Clip(id: "ready_02", text: "已经就绪，随时叫我"),
            Clip(id: "ready_03", text: "连接好了，叫我就行"),
        ],
        .done: [
            Clip(id: "done_01", text: "已经帮你处理好了"),
            Clip(id: "done_02", text: "操作已经完成了"),
            Clip(id: "done_03", text: "搞定啦，都处理好了"),
        ],
    ]

    private static var lastPicked = [VoicePackKind: String]()
    private static var decodedCache = [String: [Float]]()
    nonisolated private static let targetFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!

    private static let textToID: [String: String] = {
        var map = [String: String]()
        for list in catalog.values {
            for clip in list {
                map[clip.text] = clip.id
            }
        }
        return map
    }()

    /// O(1) 判断播报文本是否命中内置本地语音包（命中时不走云端 TTS 计费）。
    static func hasBundledClip(matching text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return textToID[trimmed] != nil
    }

    /// 若播报文本精确命中内置 Vivi 2.0 预生成语音，直接返回本地解码后的 PCM（0ms 零网络延迟）。
    static func localSamples(matching text: String) -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = textToID[trimmed] else { return nil }
        return samples(for: id)
    }

    /// 随机挑选一条短语音，保证相邻两次不重复。
    static func pick(_ kind: VoicePackKind) -> Clip {
        let list = catalog[kind] ?? [Clip(id: "ack_01", text: "收到，马上处理")]
        if list.count <= 1 { return list[0] }
        let previous = lastPicked[kind]
        let candidates = list.filter { $0.id != previous }
        let chosen = candidates.randomElement() ?? list[0]
        lastPicked[kind] = chosen.id
        return chosen
    }

    /// 在后台线程异步预热最常用的唤醒与收到语音，绝不阻塞主线程 UI 或音频启动。
    static func warmCommon() {
        let ids = [VoicePackKind.wake, .ack, .stop, .ready]
            .flatMap { (catalog[$0] ?? []).prefix(3).map(\.id) }
            .filter { decodedCache[$0] == nil }
        guard !ids.isEmpty else { return }
        Task.detached(priority: .utility) {
            var pairs = [(String, [Float])]()
            for id in ids {
                if let url = Bundle.main.url(forResource: id, withExtension: "m4a", subdirectory: "VoicePacks")
                    ?? Bundle.main.url(forResource: id, withExtension: "m4a"),
                   let decoded = decodeTo24kMono(url: url), !decoded.isEmpty {
                    pairs.append((id, decoded))
                }
            }
            let ready = pairs
            await MainActor.run {
                for (id, pcm) in ready {
                    if decodedCache[id] == nil { decodedCache[id] = pcm }
                }
            }
        }
    }

    /// 加载并解码内置 `.m4a` 为 24kHz 单声道 Float32 PCM 数组，供 `SpokenReply` 直接调度播放。
    static func samples(for clipID: String) -> [Float]? {
        if let cached = decodedCache[clipID] { return cached }
        guard let url = Bundle.main.url(forResource: clipID, withExtension: "m4a", subdirectory: "VoicePacks")
            ?? Bundle.main.url(forResource: clipID, withExtension: "m4a") else {
            return nil
        }
        guard let decoded = decodeTo24kMono(url: url), !decoded.isEmpty else { return nil }
        decodedCache[clipID] = decoded
        return decoded
    }

    nonisolated private static func decodeTo24kMono(url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let inputFormat = file.processingFormat
        let totalFrames = AVAudioFrameCount(file.length)
        guard totalFrames > 0,
              let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: totalFrames) else { return nil }
        do {
            try file.read(into: inputBuffer)
        } catch {
            return nil
        }
        if inputFormat.sampleRate == targetFormat.sampleRate && inputFormat.channelCount == 1,
           let channel = inputBuffer.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: channel, count: Int(inputBuffer.frameLength)))
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else { return nil }
        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let outCap = AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)) + 128
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else { return nil }
        var fed = false
        var convError: NSError?
        converter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if fed {
                outStatus.pointee = .endOfStream
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return inputBuffer
        }
        guard convError == nil, outBuffer.frameLength > 0, let channel = outBuffer.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: channel, count: Int(outBuffer.frameLength)))
    }
}
