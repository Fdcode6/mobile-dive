import AVFAudio
import Foundation
import NaturalLanguage
#if canImport(UIKit)
import UIKit
#endif

/// Reads Skydive's answers out loud, with the better voice or the phone's own.
/// iOS won't let an app that shares the screen start sound from behind another
/// app. So silence plays from the moment sharing begins, and the voice joins it.
/// The shared microphone has no echo cancelling. Skydive hears the voice too,
/// unless its owner chose to pause the microphone until it has finished.
@MainActor final class SpokenReply {
    private var synthesizer = SpokenReply.fresh()
    private var systemSpeech = false
    private let microphone: MicRoute
    private var voices = [String: AVSpeechSynthesisVoice]()
    private var turn: Task<Void, Never>?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var chimePlayer: AVAudioPlayerNode?
    private static let sound = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    /// When the better voice's last sound ends.
    private var until = 0.0
    /// What has been handed to a voice since the last silence.
    private var voiced = ""
    /// Seconds and sound levels, for the report. Never the words.
    var onSpoken: ((String) -> Void)?

    init(_ microphone: MicRoute) {
        self.microphone = microphone
    }
    private static func fresh(systemSpeech: Bool = false) -> AVSpeechSynthesizer {
        let next = AVSpeechSynthesizer()
        // The call's own audio session, so the microphone keeps its settings.
        next.usesApplicationAudioSession = !systemSpeech
        return next
    }
    @discardableResult func begin(systemSpeech: Bool) -> Bool {
        if self.systemSpeech != systemSpeech {
            self.systemSpeech = systemSpeech
            synthesizer = Self.fresh(systemSpeech: systemSpeech)
        }
        prepare()
        return !systemSpeech && engine?.isRunning == true && player?.isPlaying == true
    }
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    /// An answer is being read out. Never longer than any voice needs.
    var talking: Bool { !voiced.isEmpty }
    private var speaking: Bool { synthesizer.isSpeaking || now < until }
    /// Nothing leaks back into the microphone from these.
    private static var inEar: Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
        return !outputs.isEmpty && outputs.allSatisfy { [.headphones, .bluetoothHFP, .bluetoothLE].contains($0) }
    }

    /// Called when playback becomes available and again after interruptions.
    func prepare() {
        guard !systemSpeech, (SpeechChoice.aloud || VoiceTriggerChoice.chimeEnabled),
              engine?.isRunning != true || player?.isPlaying != true else { return }
        // A stopped engine can restart and still play nothing. Use a new one.
        chimePlayer?.stop()
        engine?.stop()
        engine = nil
        player = nil
        chimePlayer = nil
        let engine = AVAudioEngine(), player = AVAudioPlayerNode(), chimePlayer = AVAudioPlayerNode()
        engine.attach(player)
        engine.attach(chimePlayer)
        do {
            try engine.connectNode(player, to: engine.mainMixerNode, format: Self.sound)
            try engine.connectNode(chimePlayer, to: engine.mainMixerNode, format: Self.sound)
            try engine.start()
            try player.playAudio()
            try chimePlayer.playAudio()
        } catch {
            engine.stop()
            return
        }
        self.engine = engine
        self.player = player
        self.chimePlayer = chimePlayer
        if SpeechChoice.aloud {
            BetterVoice.shared.warm()
            VoicePacks.warmCommon()
        }
    }
    /// The call is over.
    func finish() {
        stop()
        chimePlayer?.stop()
        engine?.stop()
        engine = nil
        player = nil
        chimePlayer = nil
    }

    /// 播放极短、柔和的交互确认音（独立音轨，不会被 TTS 的 hush() 截断，后台操控其他 App 时也能稳定发声）。
    func chime(_ kind: VoiceChimeKind) {
        #if canImport(UIKit)
        let style: UIImpactFeedbackGenerator.FeedbackStyle = kind == .stop ? .medium : .light
        let feedback = UIImpactFeedbackGenerator(style: style)
        feedback.impactOccurred()
        #endif
        guard VoiceTriggerChoice.chimeEnabled else { return }
        prepare()
        guard engine?.isRunning == true, let chimePlayer else { return }
        let samples = Self.makeChimeSamples(kind)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.sound, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        chimePlayer.scheduleBuffer(buffer, completionHandler: nil)
    }

    private static func makeChimeSamples(_ kind: VoiceChimeKind) -> [Float] {
        let sr = sound.sampleRate
        func tone(freq: Double, duration: Double, amp: Double) -> [Float] {
            let count = max(1, Int(sr * duration))
            var out = [Float](repeating: 0, count: count)
            let attack = min(count / 5, Int(sr * 0.012))
            for i in 0..<count {
                let t = Double(i) / sr
                let env: Double
                if i < attack {
                    env = Double(i) / Double(max(1, attack))
                } else {
                    let progress = Double(i - attack) / Double(max(1, count - attack))
                    env = pow(max(0, 1 - progress), 1.8)
                }
                out[i] = Float(sin(2 * .pi * freq * t) * amp * env)
            }
            return out
        }
        switch kind {
        case .wake:
            // 上扬双音（D5 -> A5），提示“我在听”
            return tone(freq: 587.33, duration: 0.068, amp: 0.14) + tone(freq: 880.0, duration: 0.095, amp: 0.16)
        case .ack:
            // 清脆单“叮”（G5），提示“收到指令，开干”
            return tone(freq: 783.99, duration: 0.085, amp: 0.13)
        case .stop:
            // 柔和下降双音（E5 -> A4），提示“已刹停”
            return tone(freq: 659.25, duration: 0.068, amp: 0.14) + tone(freq: 440.0, duration: 0.095, amp: 0.15)
        }
    }

    func say(_ text: String) {
        guard SpeechChoice.aloud else { return }
        prepare()
        if !systemSpeech && (engine?.isRunning != true || player?.isPlaying != true) {
            begin(systemSpeech: true)
        }
        // An answer that grew carries on. A new one replaces the old.
        let more = speaking && !voiced.isEmpty && text.hasPrefix(voiced)
        let words = (more ? String(text.dropFirst(voiced.count)) : text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        turn?.cancel()
        if !more { hush() }
        // A system-managed voice may be using a different output route.
        let inEar = !systemSpeech && Self.inEar, open = inEar || SpeechChoice.open
        microphone.speaking(muted: !open)
        // Asked, not told, when it ends. A missed callback would leave
        // Skydive deaf for the rest of the call.
        turn = Task { [weak self] in
            guard let self else { return }
            let start = now, language = Self.language(of: words)
            var usedCloud = false
            var thought = 0.0
            if !systemSpeech, let localPack = VoicePacks.localSamples(matching: words), !localPack.isEmpty {
                // 命中内置豆包 Vivi 2.0 预生成语音：0ms 瞬时本地播放，零网络等待！
                voiced = text
                play(localPack)
                usedCloud = true
            } else if !systemSpeech, Brain.chosen.isDoubao && DoubaoVault.hasSpeech {
                let firstChunk = Double.infinity
                var firstLatency = firstChunk
                voiced = text
                usedCloud = await DoubaoTTS.stream(text: words) { [weak self] floats in
                    guard let self, !Task.isCancelled else { return }
                    if firstLatency == firstChunk { firstLatency = self.now - start }
                    self.play(floats)
                }
                if firstLatency < firstChunk { thought = firstLatency }
                guard !Task.isCancelled else { return }
            }
            let sound: [Float]?
            if usedCloud || systemSpeech {
                sound = nil
            } else {
                sound = await BetterVoice.shared.sound(for: words, language: language)
                guard !Task.isCancelled else { return }
                thought = now - start
            }
            if !usedCloud {
                if let sound { play(sound) } else {
                    let utterance = AVSpeechUtterance(string: words)
                    utterance.voice = voice(for: language)
                    synthesizer.speak(utterance)
                }
            }
            voiced = text
            // Longer than any voice needs, in case one never says it is done.
            let limit = max(until, now + 3 + 0.3 * Double(text.count))
            repeat { do { try await Task.sleep(for: .milliseconds(80)) } catch { return } }
                while now - start < thought + 0.5 || (speaking && now < limit)
            // The room still echoes for a moment after speaker playback ends.
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            voiced = ""
            let voiceName = usedCloud ? "doubao-tts" : (sound == nil ? "basic" : "better")
            onSpoken?(String(format: "%.1f s · %@ voice after %d ms · %@ · microphone %@ · %@", now - start - thought, voiceName,
                             Int(thought * 1000), inEar ? "headphones" : "speaker", open ? "open" : "paused", microphone.listening()))
        }
    }

    func stop() {
        turn?.cancel()
        turn = nil
        hush()
        _ = microphone.listening()
    }
    private func hush() {
        voiced = ""
        if now < until {
            until = 0
            player?.stop()
            try? player?.playAudio()
        }
        if synthesizer.isSpeaking {
            // One that is cut off and spoken to again can claim to be
            // speaking for good. Start over with another.
            synthesizer.stopSpeaking(at: .immediate)
            synthesizer = Self.fresh(systemSpeech: systemSpeech)
        }
    }
    private func play(_ sound: [Float]) {
        guard let player, let buffer = AVAudioPCMBuffer(pcmFormat: Self.sound, frameCapacity: AVAudioFrameCount(sound.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        sound.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: sound.count) }
        player.scheduleBuffer(buffer, completionHandler: nil)
        until = max(until, now) + Double(sound.count) / Self.sound.sampleRate
    }

    /// Such as "en". A few words aren't enough to tell, so those are the owner's.
    private static func language(of text: String) -> String {
        let home = Locale.preferredLanguages.first ?? "en-US"
        let guess = text.count < 12 ? nil : NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
        return String((guess ?? home).prefix { $0 != "-" })
    }
    /// The best voice of the phone's own for a language.
    private func voice(for language: String) -> AVSpeechSynthesisVoice? {
        if let known = voices[language] { return known }
        let home = Locale.preferredLanguages.first ?? "en-US"
        let found = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.prefix { $0 != "-" } == language && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice)
        }
        let local = found.contains { $0.language == home } ? home : found.first?.language
        let better = found.filter { $0.quality != .default }
            .max { ($0.quality.rawValue, $0.language == local ? 1 : 0) < ($1.quality.rawValue, $1.language == local ? 1 : 0) }
        let chosen = better ?? local.flatMap(AVSpeechSynthesisVoice.init(language:))
        voices[language] = chosen
        return chosen
    }
}
