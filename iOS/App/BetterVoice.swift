import Foundation
import Observation
#if canImport(DiveVoice)
import DiveVoice
#endif

/// The voice for spoken replies. It's fetched once, when they are turned on, and
/// then works on the phone alone. Until then the phone's own voice speaks.
@MainActor @Observable final class BetterVoice {
    static let shared = BetterVoice()
    enum State: Equatable { case none, loading(Double), ready, failed }
    private(set) var state = State.none
    /// False once it has taken the app down on this phone.
    @ObservationIgnored private var trusted = UserDefaults.standard.object(forKey: SpeechChoice.better) as? Bool ?? true

    #if canImport(DiveVoice)
    @ObservationIgnored private let folder = URL.applicationSupportDirectory.appending(path: "BetterVoice")
    /// There while the voice works. Still there at launch, it took the app down.
    @ObservationIgnored private lazy var trying = folder.appending(path: "trying")
    @ObservationIgnored private lazy var voice = ReplyVoice(folder)

    private init() {
        guard VoiceFiles.complete(in: folder) else { return }
        state = .ready
        if FileManager.default.fileExists(atPath: trying.path) {
            try? FileManager.default.removeItem(at: trying)
            trusted = false
            UserDefaults.standard.set(false, forKey: SpeechChoice.better)
        }
    }
    private func fetch(_ progress: @escaping @Sendable (Double) -> Void) async throws {
        try await VoiceFiles.download(to: folder, progress: progress)
    }
    func reads(_ language: String) -> Bool { trusted && state == .ready && ReplyVoice.speaks(language) }
    /// Load it before the first answer needs it.
    func warm() {
        guard trusted, state == .ready else { return }
        Task { _ = await sound(for: "", language: "en") }
    }
    /// Nil when it can't, and the phone's own voice should.
    func sound(for text: String, language: String) async -> [Float]? {
        guard reads(language) else { return nil }
        FileManager.default.createFile(atPath: trying.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: trying) }
        if text.isEmpty { try? await voice.load(); return nil }
        guard let sound = try? await voice.sound(for: text, language: language), !sound.isEmpty else { return nil }
        return sound
    }
    #else
    private init() {}
    private func warm() {}
    private func fetch(_ progress: @escaping @Sendable (Double) -> Void) async throws {
        for step in 1...10 { try await Task.sleep(for: .milliseconds(150)); progress(Double(step) / 10) }
    }
    #endif

    /// Safe to call any time. It picks up where an earlier try stopped.
    func get() {
        guard trusted, state == .none || state == .failed else { return }
        state = .loading(0)
        Task {
            do {
                try await fetch { part in
                    Task { @MainActor in if case .loading = BetterVoice.shared.state { BetterVoice.shared.state = .loading(part) } }
                }
                state = .ready
                warm()
            } catch { state = .failed }
        }
    }
    var note: String {
        if case .loading(let part) = state { return "Preparing… \(Int(part * 100))%" }
        return "Hear Skydive’s answers"
    }
}
