import Foundation

/// 豆包语音合成 TTS 2.0（Vivi 2.0）流式 HTTP 客户端。
/// 优先使用单向流式 `/api/v3/tts/unidirectional`，直接输出 24kHz 单声道 Float32 PCM，
/// 复用 SpokenReply 常驻 AVAudioEngine；失败时返回 nil/false，由上层无缝回落至系统语音。
enum DoubaoTTS {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        return URLSession(configuration: config)
    }()

    /// 内存缓存极短常用提示语（如“好了，请说”“好的”），下次播放 0 ms 瞬时响应且不重复计费。
    @MainActor private static var cueCache = [String: [Float]]()

    /// 逐块接收 PCM Float32，首包到达即可立刻送入 AVAudioPlayerNode 开播。
    /// 返回是否成功输出过音频。
    static func stream(
        text: String,
        config: DoubaoConfig? = nil,
        onChunk: @escaping @MainActor ([Float]) -> Void
    ) async -> Bool {
        let active = config ?? DoubaoVault.read()
        guard let active, active.hasSpeech else { return false }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return false }
        let shouldCache = words.count <= 12
        if shouldCache, let cached = await MainActor.run(body: { cueCache[words] }), !cached.isEmpty {
            await onChunk(cached)
            return true
        }
        guard let body = try? DoubaoTTSProtocol.makeRequestBody(
            text: words,
            speaker: active.speaker.isEmpty ? DoubaoTTSProtocol.defaultSpeaker : active.speaker,
            sampleRate: DoubaoTTSProtocol.sampleRate
        ) else { return false }

        var request = URLRequest(url: DoubaoTTSProtocol.httpEndpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue(active.speechKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue(
            active.ttsResourceID.isEmpty ? DoubaoTTSProtocol.defaultResourceID : active.ttsResourceID,
            forHTTPHeaderField: "X-Api-Resource-Id"
        )
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Request-Id")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        var played = false
        var residual = Data()
        var collected = shouldCache ? [Float]() : []
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
            for try await line in bytes.lines {
                try Task.checkCancellation()
                switch try DoubaoTTSProtocol.parseLine(line) {
                case .audio(let chunk):
                    // 保证按偶数个字节切分 Int16 采样点，避免跨块拆坏一个采样点。
                    var combined = residual
                    combined.append(chunk)
                    let usable = (combined.count / 2) * 2
                    guard usable > 0 else { residual = combined; continue }
                    let slice = combined.prefix(usable)
                    residual = Data(combined.dropFirst(usable))
                    let floats = DoubaoTTSProtocol.pcm16ToFloats(Data(slice))
                    if !floats.isEmpty {
                        played = true
                        if shouldCache { collected.append(contentsOf: floats) }
                        await onChunk(floats)
                    }
                case .finished:
                    if shouldCache && !collected.isEmpty {
                        let copy = collected
                        await MainActor.run { cueCache[words] = copy }
                    }
                    return played
                case .ignored:
                    continue
                }
            }
            if shouldCache && !collected.isEmpty {
                let copy = collected
                await MainActor.run { cueCache[words] = copy }
            }
            return played
        } catch {
            return played
        }
    }
}
