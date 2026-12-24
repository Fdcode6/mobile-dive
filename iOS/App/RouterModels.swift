import Foundation

/// Measured on December 22, 2026: two rounds of seven requests in Apple's own
/// apps on an iPhone 18 Pro simulator, through the app's own code. Right means
/// the phone showed the result and the answer came within 50 seconds. `pace` is
/// the median until a whole step arrives, from a separate test of 21 taps.
/// Terra did its requests on the standard tier, which is slower, and ran out of
/// time twice. More in Docs/Checks.md.
extension RouterModel {
    static let tested = [
        RouterModel(id: "openai/gpt-6.1-terra", name: "GPT-6.1 Terra, fast tier", maker: "OpenAI", pixels: true, chains: true,
                    reasoning: #"{"effort":"none"}"#, extra: #"{"service_tier":"priority"}"#, pace: 0.8, passed: 12, cents: 50),
        RouterModel(id: "anthropic/claude-sonnet-5.6", name: "Claude Sonnet 5.6", maker: "Anthropic", pixels: true,
                    reasoning: #"{"effort":"low"}"#, pace: 1.3, passed: 14, cents: 69),
        RouterModel(id: "anthropic/claude-opus-5.6", name: "Claude Opus 5.6", maker: "Anthropic", pixels: true,
                    reasoning: #"{"effort":"low"}"#, pace: 1.8, passed: 14, cents: 123),
        RouterModel(id: "anthropic/claude-haiku-5.5", name: "Claude Haiku 5.5", maker: "Anthropic", pixels: true,
                    reasoning: #"{"enabled":false}"#, pace: 1.1, passed: 11, cents: 6),
        RouterModel(id: "deepseek/deepseek-v4.1-flash-1214", name: "DeepSeek V4.1 Flash", maker: "DeepSeek", pixels: false,
                    reasoning: #"{"enabled":false}"#, pace: 0.5, passed: 10, cents: 20),
    ]
    static let trials = 14

    /// 火山方舟专属隔离接入点映射（独立限流与账单隔离）。
    static let doubaoDedicatedEndpoints: [String: String] = [
        "doubao-seed-2-2-turbo-261215": "ep-20261224183837-kkwsf",
        "deepseek-v4-1-flash-261214": "ep-20261224184304-b98kw",
        "doubao-seed-2-1-pro-260915": "ep-20261224184155-mzwkv",
    ]

    var doubaoDedicatedEndpoint: String? { Self.doubaoDedicatedEndpoints[id] }

    /// 火山方舟精简高智商视觉多模态主力模型清单（2026-12-24 实测）。
    /// 统一使用 0–1000 归一化坐标（pixels = false）。
    static let doubaoTested = [
        RouterModel(id: "doubao-seed-2-2-turbo-261215", name: "Doubao-Seed 2.2 Turbo", maker: "火山方舟", pixels: false,
                    chains: true, reasoning: #"{"effort":"none"}"#, pace: 1.8, passed: nil, cents: 20),
        RouterModel(id: "deepseek-v4-1-flash-261214", name: "DeepSeek V4.1 Flash (VLM)", maker: "火山方舟", pixels: false,
                    chains: true, reasoning: #"{"effort":"none"}"#, pace: 1.5, passed: nil, cents: 8),
        RouterModel(id: "doubao-seed-2-1-pro-260915", name: "Doubao-Seed 2.1 Pro", maker: "火山方舟", pixels: false,
                    chains: true, reasoning: #"{"effort":"minimal"}"#, pace: 2.2, passed: nil, cents: 45),
    ]
}
extension RouterSetup.Preset {
    var model: RouterModel {
        switch self {
        case .fastest: RouterModel.tested[0]
        case .balanced: RouterModel.tested[1]
        case .careful: RouterModel.tested[2]
        }
    }
    var doubaoModel: RouterModel {
        switch self {
        case .fastest: RouterModel.doubaoTested[1] // DeepSeek V4.1 Flash (VLM)
        case .balanced: RouterModel.doubaoTested[0] // Doubao-Seed 2.2 Turbo 默认推荐
        case .careful: RouterModel.doubaoTested[2] // Doubao-Seed 2.1 Pro
        }
    }
}
