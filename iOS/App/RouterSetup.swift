import Foundation

/// A model that looks at the screen and picks the steps.
struct RouterModel: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var maker: String
    /// Claude and GPT count in pixels of the picture, others in thousandths.
    var pixels: Bool
    /// GPT sends one step at a time, so its tap can carry the next ones along.
    var chains: Bool?
    /// OpenRouter's `reasoning` setting as JSON. Thinking first costs time on every step.
    var reasoning: String?
    /// More request settings as JSON, such as a faster service tier.
    var extra: String?
    /// Our own test, if it took part: seconds to choose a step, requests done
    /// right out of `trials`, and what ten requests cost in US cents.
    var pace: Double?
    var passed: Int?
    var cents: Double?

    /// One the owner named that isn't in OpenRouter's list.
    static func named(_ id: String) -> Self {
        let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
        return Self(id: id, name: parts.last ?? id, maker: parts.count > 1 ? parts[0].capitalized : "OpenRouter",
                    pixels: counted(id), chains: id.hasPrefix("openai/") ? true : nil)
    }
    static func counted(_ id: String) -> Bool { ["anthropic/", "openai/"].contains { id.hasPrefix($0) } }
}

/// The owner's own request settings, on top of whichever model is chosen.
/// Nil keeps ours.
struct RouterTuning: Codable, Equatable, Sendable {
    enum Thinking: String, Codable, CaseIterable, Identifiable, Sendable {
        case off, minimal, low, medium, high
        var id: String { rawValue }
    }
    var thinking: Thinking?
    /// The longest side of the picture. Bigger is easier to read and slower.
    var side: Int?
    /// Whether taps count in pixels of the picture or in thousandths of it.
    var pixels: Bool?
    var temperature: Double?
    /// Added to the instructions, and JSON added to every request.
    var words: String?
    var json: String?

    /// The phone's keyboard likes to write curly quotes.
    static func object(_ json: String?) -> [String: Any]? {
        guard let json else { return nil }
        let plain = json.replacingOccurrences(of: "[\u{201C}\u{201D}]", with: "\"", options: .regularExpression)
        return try? JSONSerialization.jsonObject(with: Data(plain.utf8)) as? [String: Any]
    }
    var changes: Int {
        [thinking != nil, side != nil, pixels != nil, temperature != nil, words?.isEmpty == false, Self.object(json)?.isEmpty == false].count { $0 }
    }
}

/// What listens, what acts and how eager both are.
struct RouterSetup: Codable, Equatable, Sendable {
    enum Provider: String, Codable, Sendable {
        case openRouter, doubao
        var chatURL: URL {
            switch self {
            case .openRouter: URL(string: "https://openrouter.ai/api/v1/chat/completions")!
            case .doubao: URL(string: "https://ark.cn-beijing.volces.com/api/v3/chat/completions")!
            }
        }
        var label: String { self == .doubao ? "火山方舟" : "OpenRouter" }
    }
    enum Ears: String, Codable, CaseIterable, Identifiable, Sendable {
        case scribe3 = "elevenlabs/scribe-v3-live", scribe2 = "elevenlabs/scribe-v2-realtime"
        var id: String { rawValue }
        var name: String { self == .scribe3 ? "Scribe v3 Live" : "Scribe v2 Realtime" }
        /// v3 also says how likely it is that the owner has finished.
        var foresees: Bool { self == .scribe3 }
    }
    private var vendor: Provider?
    var provider: Provider {
        get { vendor ?? .openRouter }
        set { vendor = newValue == .openRouter ? nil : newValue }
    }
    var hands: RouterModel
    var ears = Ears.scribe3
    /// Think as soon as the owner seems to have finished, and open a named app
    /// while they are still talking.
    var eager = true
    /// Do "Open Maps" or "Go home" without a model.
    var instant = true
    /// Optional, so a setup saved by an earlier build still opens.
    private var tuned: RouterTuning?
    var tuning: RouterTuning {
        get { tuned ?? RouterTuning() }
        set { tuned = newValue == RouterTuning() ? nil : newValue }
    }
    init(hands: RouterModel, provider: Provider = .openRouter) {
        self.hands = hands
        self.vendor = provider == .openRouter ? nil : provider
    }
    /// 豆包当前思考深度档位（nil 表示自动：平时 minimal 极速，卡壳时守卫自动升至 low）。
    var doubaoThinkingTitle: String {
        switch tuning.thinking {
        case nil: return "自动"
        case .off, .minimal: return "极速"
        case .low: return "轻度"
        case .medium: return "中度"
        case .high: return "深度"
        }
    }

    /// 当前模型显示名。
    var doubaoModelTitle: String {
        hands.name
    }

    /// 供顶部标签/设置摘要展示的简短思考后缀（自动模式不额外占字数）。
    var doubaoThinkingBadge: String? {
        switch tuning.thinking {
        case nil: return nil
        case .off, .minimal: return "极速思考"
        case .low: return "轻度思考"
        case .medium: return "中度思考"
        case .high: return "深度思考"
        }
    }

    /// How many of the settings under Advanced its owner has changed.
    var changes: Int { tuning.changes + (eager ? 0 : 1) + (instant ? 0 : 1) }

    /// DeepSeek V4.1 Flash 的 reasoning_effort 枚举为 none/low/high，不支持 minimal/medium；Doubao-Seed 2.2 Turbo 原生支持全部 5 档（none/minimal/low/medium/high）。
    static func usesNoneReasoningScale(_ modelID: String) -> Bool {
        modelID.hasPrefix("deepseek-v4-1-flash")
            || modelID == RouterModel.doubaoDedicatedEndpoints["deepseek-v4-1-flash-261214"]
    }

    /// Everything in a request but its words, picture and tools.
    /// `boostThinking`: 守卫检测到卡壳或连续失败时，临时抬升思考深度（none/minimal -> low）以破局。
    func options(for hands: RouterModel, boostThinking: Bool = false) -> [String: Any] {
        if provider == .doubao {
            let dedicatedEndpoint = RouterModel.doubaoDedicatedEndpoints[hands.id]
            let usesNoneScale = Self.usesNoneReasoningScale(hands.id)
            var body: [String: Any] = [
                "model": dedicatedEndpoint ?? hands.id, "stream": true,
                "stream_options": ["include_usage": true],
                "temperature": tuning.temperature ?? 0,
                "max_tokens": 1200, "tool_choice": "auto",
            ]
            if let reasoning = RouterTuning.object(hands.reasoning), let effort = reasoning["effort"] as? String {
                let resolvedEffort: String
                if usesNoneScale && effort == "minimal" {
                    resolvedEffort = "none"
                } else if usesNoneScale && effort == "medium" {
                    resolvedEffort = "high"
                } else {
                    resolvedEffort = effort
                }
                body["reasoning_effort"] = resolvedEffort
                if resolvedEffort == "low" {
                    body["max_tokens"] = max((body["max_tokens"] as? Int) ?? 1200, 2400)
                } else if resolvedEffort == "medium" || resolvedEffort == "high" {
                    body["max_tokens"] = 8000
                }
            }
            if let thinking = tuning.thinking {
                let effort: String
                switch thinking {
                case .off, .minimal:
                    effort = usesNoneScale ? "none" : "minimal"
                case .low:
                    effort = "low"
                    body["max_tokens"] = max((body["max_tokens"] as? Int) ?? 1200, 2400)
                case .medium:
                    effort = usesNoneScale ? "high" : "medium"
                    body["max_tokens"] = 8000
                case .high:
                    effort = "high"
                    body["max_tokens"] = 8000
                }
                body["reasoning_effort"] = effort
            } else if boostThinking {
                // 用户未手动锁死思考档位时，卡壳破局窗口临时升档（none/minimal -> low，low -> high/medium）以深度推理破局
                let current = body["reasoning_effort"] as? String ?? (usesNoneScale ? "none" : "minimal")
                if current == "none" || current == "minimal" {
                    body["reasoning_effort"] = "low"
                    body["max_tokens"] = max((body["max_tokens"] as? Int) ?? 1200, 2400)
                } else if current == "low" {
                    body["reasoning_effort"] = usesNoneScale ? "high" : "medium"
                    body["max_tokens"] = 8000
                }
            }
            for (key, value) in RouterTuning.object(hands.extra) ?? [:] where !["messages", "tools", "stream"].contains(key) {
                body[key] = value
            }
            for (key, value) in RouterTuning.object(tuning.json) ?? [:] where !["messages", "tools", "stream"].contains(key) {
                body[key] = value
            }
            return body
        }
        var body: [String: Any] = [
            "model": hands.id, "stream": true, "temperature": tuning.temperature ?? 0, "max_tokens": 1200, "tool_choice": "auto",
            "provider": ["sort": "latency", "data_collection": "deny"], "usage": ["include": true],
        ]
        func add(_ json: String?) {
            for (key, value) in RouterTuning.object(json) ?? [:] where !["messages", "tools", "stream"].contains(key) {
                // Naming a provider shouldn't lose the rest of our rules for them.
                if key == "provider", let old = body[key] as? [String: Any], let new = value as? [String: Any] { body[key] = old.merging(new) { $1 } } else { body[key] = value }
            }
        }
        add(hands.extra)
        body["reasoning"] = RouterTuning.object(hands.reasoning)
        if let thinking = tuning.thinking {
            body["reasoning"] = ["effort": thinking == .off ? "none" : thinking.rawValue]
            // Thoughts count toward the length of an answer.
            if [.medium, .high].contains(thinking) { body["max_tokens"] = 8000 }
        } else if boostThinking {
            body["reasoning"] = ["effort": "low"]
            body["max_tokens"] = max((body["max_tokens"] as? Int) ?? 1200, 2400)
        }
        add(tuning.json)
        return body
    }

    private static let slot = "router-setup"
    private static let doubaoSlot = "doubao-setup"
    static let legacy22TurboDefaultFlag = "doubao-default-22turbo-v1"
    @MainActor private static var kept: Self?
    @MainActor private static var keptDoubao: Self?

    @MainActor static func resetDoubaoCacheForTesting() {
        keptDoubao = nil
    }

    @MainActor static var saved: Self {
        get {
            if let kept { return kept }
            let read = UserDefaults.standard.data(forKey: slot).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }.map { setup in
                // Tested models keep the settings this version of the app ships.
                var setup = setup
                if let known = RouterModel.tested.first(where: { $0.id == setup.hands.id }) { setup.hands = known }
                return setup
            } ?? Self(hands: Preset.balanced.model)
            kept = read
            return read
        }
        set {
            kept = newValue
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: slot)
        }
    }
    @MainActor static var doubaoSaved: Self {
        get {
            if let keptDoubao { return keptDoubao }
            let hadLegacy22TurboDefault = UserDefaults.standard.bool(forKey: legacy22TurboDefaultFlag)
            var migrated = false
            var read = UserDefaults.standard.data(forKey: doubaoSlot).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }.map { setup in
                var setup = setup
                setup.provider = .doubao
                // 思考深度全程自动托管（DeepSeek 平时 low、遇阻升 high；2.2 Turbo 平时 minimal 极速、遇阻升 low）
                if setup.tuning.thinking != nil {
                    var t = setup.tuning
                    t.thinking = nil
                    setup.tuning = t
                    migrated = true
                }
                if let known = RouterModel.doubaoTested.first(where: { $0.id == setup.hands.id }) {
                    setup.hands = known
                } else {
                    // 已下线的旧版豆包视觉模型配置自动收敛到默认省钱主力 DeepSeek V4.1 Flash
                    setup.hands = Preset.balanced.doubaoModel
                    migrated = true
                }
                return setup
            } ?? Self(hands: Preset.balanced.doubaoModel, provider: .doubao)
            if hadLegacy22TurboDefault {
                UserDefaults.standard.removeObject(forKey: legacy22TurboDefaultFlag)
                if read.hands.id != Preset.balanced.doubaoModel.id {
                    read.hands = Preset.balanced.doubaoModel
                    migrated = true
                }
            }
            if migrated {
                UserDefaults.standard.set(try? JSONEncoder().encode(read), forKey: doubaoSlot)
            }
            keptDoubao = read
            return read
        }
        set {
            var copy = newValue
            copy.provider = .doubao
            keptDoubao = copy
            UserDefaults.standard.removeObject(forKey: legacy22TurboDefaultFlag)
            UserDefaults.standard.set(try? JSONEncoder().encode(copy), forKey: doubaoSlot)
        }
    }

    /// Three places between fast and careful.
    enum Preset: Int, CaseIterable, Identifiable, Sendable {
        case fastest, balanced, careful
        var id: Int { rawValue }
    }
    var preset: Preset? {
        Preset.allCases.first { (provider == .doubao ? $0.doubaoModel.id : $0.model.id) == hands.id }
    }
}

/// The last call, in numbers only. Shown to its owner, kept on this phone.
struct RouterTally: Codable, Equatable, Sendable {
    var model: String
    var ended = Date()
    var requests = 0, steps = 0
    /// From the end of the owner's voice to the first step, and from step to step.
    var first: Double?
    var each: Double?
    var dollars = 0.0

    private static let slot = "router-tally"
    static var last: Self? {
        get { UserDefaults.standard.data(forKey: slot).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: slot) }
    }
    static func middle(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.sorted()[values.count / 2]
    }
}

/// OpenRouter's public list and the owner's own balance.
enum RouterCatalog {
    static func models() async throws -> [RouterModel] {
        let (data, _) = try await URLSession(configuration: .ephemeral).data(from: URL(string: "https://openrouter.ai/api/v1/models")!)
        return read(data)
    }
    /// Only models that can see a picture and answer with steps.
    static func read(_ data: Data) -> [RouterModel] {
        let all = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [[String: Any]] ?? []
        return all.compactMap { entry in
            guard let id = entry["id"] as? String, !id.contains(":"), !id.hasPrefix("~"), !id.hasPrefix("openrouter/"),
                  let shape = entry["architecture"] as? [String: Any],
                  (shape["input_modalities"] as? [String])?.contains("image") == true, (shape["output_modalities"] as? [String])?.contains("text") == true,
                  (entry["supported_parameters"] as? [String])?.contains("tools") == true else { return nil }
            if let known = RouterModel.tested.first(where: { $0.id == id }) { return known }
            let full = entry["name"] as? String ?? id, parts = full.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let price = entry["pricing"] as? [String: Any]
            func cost(_ key: String) -> Double { Double(price?[key] as? String ?? "") ?? 0 }
            let thought = entry["reasoning"] as? [String: Any], efforts = thought?["supported_efforts"] as? [String] ?? []
            let calm = thought == nil ? nil : thought?["mandatory"] as? Bool == true
                ? ["minimal", "low", "medium"].first(where: efforts.contains).map { "{\"effort\":\"\($0)\"}" } : #"{"enabled":false}"#
            // About seven steps a request, 3,000 tokens in and 70 out each.
            let cents = 10 * 7 * (3000 * cost("prompt") + 70 * cost("completion")) * 100
            return RouterModel(id: id, name: parts.last ?? id, maker: parts.count > 1 ? parts[0] : id.split(separator: "/").first.map { $0.capitalized } ?? "",
                               pixels: RouterModel.counted(id), chains: id.hasPrefix("openai/") ? true : nil, reasoning: calm, cents: cents > 0 ? cents : nil)
        }
    }
    /// A model by its full name on OpenRouter. The part after a colon, such as
    /// `:nitro`, picks how it runs, and the list leaves it out.
    static func find(_ id: String, in list: [RouterModel]) -> RouterModel? {
        let plain = id.split(separator: ":").first.map(String.init) ?? id
        guard var found = list.first(where: { $0.id == plain }) else { return nil }
        if plain != id { found = RouterModel(id: id, name: "\(found.name) (\(id.dropFirst(plain.count + 1)))", maker: found.maker, pixels: found.pixels, chains: found.chains, reasoning: found.reasoning) }
        return found
    }
    /// What is left on the key, in dollars. Nil when it has no limit.
    static func credit() async -> Double? {
        guard let key = RouterVault.read(), let (data, _) = try? await about(key),
              let body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [String: Any] else { return nil }
        return body["limit_remaining"] as? Double
    }
    static func accepts(_ key: String) async throws -> Bool {
        (try await about(key).1 as? HTTPURLResponse)?.statusCode == 200
    }
    private static func about(_ key: String) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/key")!, timeoutInterval: 10)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        return try await URLSession(configuration: .ephemeral).data(for: request)
    }
}

/// 校验火山方舟 API Key 是否有效（最小请求）。
enum DoubaoCatalog {
    static func accepts(_ arkKey: String, model: String = RouterModel.doubaoTested[0].doubaoDedicatedEndpoint ?? RouterModel.doubaoTested[0].id) async throws -> Bool {
        var request = URLRequest(url: RouterSetup.Provider.doubao.chatURL, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer " + arkKey.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "messages": [["role": "user", "content": "OK"]],
            "max_tokens": 4,
            "reasoning_effort": RouterSetup.usesNoneReasoningScale(model) ? "none" : "minimal",
        ] as [String: Any])
        let (_, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        return (response as? HTTPURLResponse)?.statusCode == 200
    }
}
