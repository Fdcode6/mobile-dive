import AVFAudio
import Foundation
import NaturalLanguage

/// Reads Skydive's answers out loud, with the better voice or the phone's own.
/// iOS won't let an app that shares the screen start sound from behind another
/// app. So silence plays from the moment sharing begins, and the voice joins it.
/// The shared microphone has no echo cancelling. Skydive hears the voice too,
/// unless its owner chose to pause the microphone until it has finished.
@MainActor final class SpokenReply {
    private var synthesizer = SpokenReply.fresh()
    private let microphone: MicRoute
    private var voices = [String: AVSpeechSynthesisVoice]()
    private var turn: Task<Void, Never>?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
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
    private static func fresh() -> AVSpeechSynthesizer {
        let next = AVSpeechSynthesizer()
        // The call's own audio session, so the microphone keeps its settings.
        next.usesApplicationAudioSession = true
        return next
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

    /// Call this while the app is in front, at the start of a call and on every
    /// return to it. A phone call or new headphones can stop the sound.
    func prepare() {
        guard SpeechChoice.aloud, engine?.isRunning != true else { return }
        // A stopped engine can restart and still play nothing. Use a new one.
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.sound)
        guard (try? engine.start()) != nil else { return }
        player.play()
        self.engine = engine
        self.player = player
        BetterVoice.shared.warm()
    }
    /// The call is over.
    func finish() {
        stop()
        engine?.stop()
        engine = nil
        player = nil
    }

    func say(_ text: String) {
        guard SpeechChoice.aloud else { return }
        prepare()
        guard engine?.isRunning == true else { onSpoken?("no sound from behind another app"); return }
        // An answer that grew carries on. A new one replaces the old.
        let more = speaking && !voiced.isEmpty && text.hasPrefix(voiced)
        let words = (more ? String(text.dropFirst(voiced.count)) : text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        turn?.cancel()
        if !more { hush() }
        let inEar = Self.inEar, open = inEar || SpeechChoice.open
        microphone.speaking(muted: !open)
        // Asked, not told, when it ends. A missed callback would leave
        // Skydive deaf for the rest of the call.
        turn = Task { [weak self] in
            guard let self else { return }
            let start = now, language = Self.language(of: words)
            var usedCloud = false
            var thought = 0.0
            if Brain.chosen.isDoubao && DoubaoVault.hasSpeech {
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
            if usedCloud {
                sound = nil
            } else {
                sound = await BetterVoice.shared.sound(for: words, language: language)
                guard !Task.isCancelled else { return }
                thought = now - start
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
            player?.play()
        }
        if synthesizer.isSpeaking {
            // One that is cut off and spoken to again can claim to be
            // speaking for good. Start over with another.
            synthesizer.stopSpeaking(at: .immediate)
            synthesizer = Self.fresh()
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
