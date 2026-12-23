import Foundation

/// Who runs the phone.
enum Brain: String, CaseIterable, Sendable {
    /// Skydive is one OpenAI model that listens, watches and acts. `mix` is a
    /// speech service and a vision model paid from OpenRouter. `doubao` uses
    /// Volcengine Ark (GUI VLM) + Doubao Streaming ASR 2.0 + Doubao TTS 2.0.
    case skydive, mix, doubao
    private static let slot = "brain"
    static var chosen: Self {
        get {
            if let saved = UserDefaults.standard.string(forKey: slot).flatMap(Self.init) { return saved }
            // 本机打包内置了火山方舟密钥时，默认直接启用豆包全链路。
            let raw = (Bundle.main.object(forInfoDictionaryKey: "VolcArkAPIKey") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty && !raw.hasPrefix("$(") { return .doubao }
            return .skydive
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: slot) }
    }
    var routed: Bool { self == .mix || self == .doubao }
    var isDoubao: Bool { self == .doubao }
    /// What the app calls it in a sentence or on a button.
    var name: String { routed ? "Mobile Dive" : "Skydive" }
    var account: String {
        switch self {
        case .skydive: "ChatGPT"
        case .mix: "OpenRouter"
        case .doubao: "火山引擎"
        }
    }
}
