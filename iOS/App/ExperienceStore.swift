import Foundation

/// 经验来源分级：机主亲授优先级最高，AI 后台复盘不可覆盖机主亲授或已置顶经验。
enum ExperienceSource: String, Codable, CaseIterable, Sendable {
    case userTaught = "user_taught"
    case recovered = "recovered"
    case pitfall = "pitfall"

    var label: String {
        switch self {
        case .userTaught: return "机主亲授"
        case .recovered: return "脱困沉淀"
        case .pitfall: return "踩坑警示"
        }
    }
}

/// 一条可跨任务复用的手机操作经验卡片（不存死坐标，只存相对视觉/交互规律）。
struct ExperienceItem: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    /// 适用场景或 App 名称（如「通知中心」「QQ邮箱」「微信」「通用」）。
    var scope: String
    /// 适用屏幕形态（通用 / 直板小屏 / 折叠展开）。
    var formFactor: DeviceFormFactor
    /// 触发场景短语（如「清理单条通知」「回到列表最顶部」）。
    var trigger: String
    /// 具体可执行经验或避坑要点（20~90 字，禁止写死像素坐标）。
    var lesson: String
    var source: ExperienceSource
    var pinned: Bool
    var hits: Int
    var misses: Int
    let createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        scope: String,
        formFactor: DeviceFormFactor,
        trigger: String,
        lesson: String,
        source: ExperienceSource,
        pinned: Bool = false,
        hits: Int = 0,
        misses: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.scope = scope
        self.formFactor = formFactor
        self.trigger = trigger
        self.lesson = lesson
        self.source = source
        self.pinned = pinned
        self.hits = hits
        self.misses = misses
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// 供日志与规划师展示的紧凑一行摘要。
    var compactLine: String {
        "[\(scope)·\(formFactor.label)] \(trigger)：\(lesson)"
    }
}

/// 本机「小白经验本」：按场景与机型形态检索、置信度升降级、自动去重与淘汰。
@MainActor final class ExperienceStore: ObservableObject {
    static let shared = ExperienceStore()
    static let autoLearnKey = "flight.autoLearn"

    /// 默认开启自动学习与沉淀。
    static var autoLearnEnabled: Bool {
        get {
            if let saved = UserDefaults.standard.object(forKey: autoLearnKey) as? Bool { return saved }
            return true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: autoLearnKey)
        }
    }

    @Published private(set) var items: [ExperienceItem] = []

    private let fileURL: URL
    private let persistEnabled: Bool
    private static let maxItems = 80

    init(persist: Bool = true, filename: String = "xiaobai-experiences.json") {
        self.persistEnabled = persist
        self.fileURL = URL.documentsDirectory.appending(path: filename)
        if persist { load() }
    }

    /// 按当前指令和机型形态检索最相关的 Top N 条经验（0ms 本地计算，避免提示词膨胀）。
    func retrieve(for query: String, formFactor: DeviceFormFactor, limit: Int = 3) -> [ExperienceItem] {
        let q = Self.normalize(query)
        guard !q.isEmpty, limit > 0 else { return [] }
        let qBigrams = Self.bigrams(q)

        let scored: [(item: ExperienceItem, score: Int)] = items.compactMap { item in
            guard item.formFactor.matches(current: formFactor) else { return nil }
            // 自动跳过高失误率的非置顶/非亲授经验
            if !item.pinned && item.source != .userTaught && item.misses >= 2 && item.hits < item.misses {
                return nil
            }
            let scopeNorm = Self.normalize(item.scope)
            let triggerNorm = Self.normalize(item.trigger)
            let lessonNorm = Self.normalize(item.lesson)

            var relevance = 0
            if !scopeNorm.isEmpty && scopeNorm != "通用" {
                if q.contains(scopeNorm) {
                    relevance += 42
                } else {
                    let scopeOverlap = Self.overlapCount(qBigrams, Self.bigrams(scopeNorm))
                    if scopeOverlap > 0 { relevance += min(24, scopeOverlap * 12) }
                }
            }

            let triggerOverlap = Self.overlapCount(qBigrams, Self.bigrams(triggerNorm))
            if triggerOverlap > 0 { relevance += min(32, triggerOverlap * 10) }

            let lessonOverlap = Self.overlapCount(qBigrams, Self.bigrams(lessonNorm))
            if lessonOverlap > 0 { relevance += min(16, lessonOverlap * 4) }

            // 必须存在实质语义关联，不把无关经验硬塞进上下文
            guard relevance >= 10 else { return nil }

            var bonus = 0
            if item.formFactor == formFactor && formFactor != .universal { bonus += 6 }
            if item.pinned { bonus += 14 }
            switch item.source {
            case .userTaught: bonus += 12
            case .recovered: bonus += 6
            case .pitfall: bonus += 3
            }
            bonus += min(12, item.hits * 2) - min(12, item.misses * 4)
            return (item, relevance + bonus)
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.item.updatedAt > rhs.item.updatedAt
            }
            .prefix(limit)
            .map(\.item)
    }

    /// 将命中的经验格式化成给前置规划师和执行官参考的精简文本块。
    static func formattedBlock(_ items: [ExperienceItem]) -> String? {
        guard !items.isEmpty else { return nil }
        let body = items.enumerated().map { idx, item in
            "\(idx + 1). [\(item.scope) · \(item.formFactor.label) · \(item.source.label)] \(item.trigger)：\(item.lesson)"
        }.joined(separator: "\n")
        return "【本机已沉淀操作经验（优先参考，仍以当前真实画面为准）】\n\(body)"
    }

    /// 写入或合并一条经验：同场景同触发器自动去重合并，绝不覆盖机主亲授或已置顶条目。
    @discardableResult
    func upsert(
        scope: String,
        formFactor: DeviceFormFactor,
        trigger: String,
        lesson: String,
        source: ExperienceSource,
        pinned: Bool = false
    ) -> (item: ExperienceItem, merged: Bool) {
        let cleanScope = Self.clip(scope, max: 18, fallback: "通用")
        let cleanTrigger = Self.clip(trigger, max: 28, fallback: "操作要点")
        let cleanLesson = Self.clip(lesson, max: 110, fallback: "")
        guard !cleanLesson.isEmpty else {
            let empty = ExperienceItem(scope: cleanScope, formFactor: formFactor, trigger: cleanTrigger, lesson: cleanLesson, source: source)
            return (empty, false)
        }

        let scopeNorm = Self.normalize(cleanScope)
        let triggerBigrams = Self.bigrams(Self.normalize(cleanTrigger))
        let lessonBigrams = Self.bigrams(Self.normalize(cleanLesson))

        if let idx = items.firstIndex(where: { existing in
            let sameScope = Self.normalize(existing.scope) == scopeNorm
            let sameForm = existing.formFactor == formFactor
            guard sameScope && sameForm else { return false }
            let trigSim = Self.jaccard(triggerBigrams, Self.bigrams(Self.normalize(existing.trigger)))
            let lessonSim = Self.jaccard(lessonBigrams, Self.bigrams(Self.normalize(existing.lesson)))
            return trigSim >= 0.45 || lessonSim >= 0.55
        }) {
            let existing = items[idx]
            // 保护机主亲授 / 已置顶条目不被低权重 AI 自动复盘覆写
            if (existing.pinned || existing.source == .userTaught) && source != .userTaught && !pinned {
                return (existing, true)
            }
            var updated = existing
            updated.trigger = cleanTrigger
            updated.lesson = cleanLesson
            updated.source = source == .userTaught ? .userTaught : (existing.source == .recovered ? .recovered : source)
            if pinned { updated.pinned = true }
            updated.misses = 0
            updated.updatedAt = Date()
            items[idx] = updated
            sortAndSave()
            return (updated, true)
        }

        let created = ExperienceItem(
            scope: cleanScope,
            formFactor: formFactor,
            trigger: cleanTrigger,
            lesson: cleanLesson,
            source: source,
            pinned: pinned || source == .userTaught
        )
        items.insert(created, at: 0)
        trimIfNeeded()
        sortAndSave()
        return (created, false)
    }

    /// 任务结束后回传命中经验的成败：成功加权，连续失败自动降权淘汰（自愈防学歪）。
    func recordOutcome(ids: [UUID], succeeded: Bool) {
        guard !ids.isEmpty else { return }
        var changed = false
        var retiredIDs = Set<UUID>()
        for id in ids {
            guard let idx = items.firstIndex(where: { $0.id == id }) else { continue }
            if succeeded {
                items[idx].hits += 1
            } else {
                items[idx].misses += 1
                let item = items[idx]
                if !item.pinned && item.source != .userTaught && item.misses >= 2 && item.misses >= item.hits + 2 {
                    retiredIDs.insert(item.id)
                }
            }
            items[idx].updatedAt = Date()
            changed = true
        }
        if !retiredIDs.isEmpty {
            items.removeAll { retiredIDs.contains($0.id) }
        }
        if changed { sortAndSave() }
    }

    func togglePin(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].pinned.toggle()
        items[idx].updatedAt = Date()
        sortAndSave()
    }

    func delete(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    func clearAll() {
        items.removeAll()
        if persistEnabled {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    func exportText() -> String {
        guard !items.isEmpty else { return "暂无已沉淀经验。" }
        return items.enumerated().map { idx, item in
            let pin = item.pinned ? "📌 " : ""
            return "\(idx + 1). \(pin)[\(item.scope) · \(item.formFactor.label) · \(item.source.label)] \(item.trigger)\n   \(item.lesson)（命中成功 \(item.hits) / 失误 \(item.misses)）"
        }.joined(separator: "\n\n")
    }

    private func trimIfNeeded() {
        while items.count > Self.maxItems {
            if let victimIdx = items.indices.reversed().first(where: { !items[$0].pinned && items[$0].source != .userTaught }) {
                items.remove(at: victimIdx)
            } else {
                items.removeLast()
            }
        }
    }

    private func sortAndSave() {
        items.sort { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.hits > rhs.hits
        }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ExperienceItem].self, from: data) else { return }
        items = decoded
    }

    private func save() {
        guard persistEnabled else { return }
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        }
    }

    private static func clip(_ raw: String, max: Int, fallback: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return fallback }
        return cleaned.count > max ? String(cleaned.prefix(max)) : cleaned
    }

    private static func normalize(_ raw: String) -> String {
        raw.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func bigrams(_ s: String) -> Set<String> {
        let chars = Array(s)
        guard chars.count >= 2 else { return chars.isEmpty ? [] : [s] }
        var out = Set<String>()
        out.reserveCapacity(chars.count - 1)
        for i in 0..<(chars.count - 1) {
            out.insert(String(chars[i...i + 1]))
        }
        return out
    }

    private static func overlapCount(_ a: Set<String>, _ b: Set<String>) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        return a.intersection(b).count
    }

    private static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty || !b.isEmpty else { return 0 }
        let inter = Double(a.intersection(b).count)
        let union = Double(a.union(b).count)
        return union > 0 ? inter / union : 0
    }
}

/// 任务结束后的后台异步复盘提炼器：只看客观动作轨迹与真实结果，不占用前台任何延迟。
enum ExperienceReflector {
    static let reflectorModelID = "doubao-seed-2-0-lite-260428"

    struct TaskTrajectory: Sendable {
        let command: String
        let steers: [String]
        let formFactor: DeviceFormFactor
        let succeeded: Bool
        let hadFriction: Bool
        let closeoutReason: String?
        let finalReply: String
        let steps: [ExecutionLogStep]
    }

    struct Draft: Equatable, Sendable {
        let scope: String
        let formFactor: DeviceFormFactor
        let trigger: String
        let lesson: String
        let source: ExperienceSource
    }

    static let systemPrompt = """
    你是 iPhone 语音助手「小白助手」的后台复盘教练。
    你的任务：根据刚才一轮手机操作的客观轨迹（每一步实际执行的动作、坐标、画面是否变化、守卫提醒、机主中途补充与最终成败），判断是否沉淀出 1 条真正有长期复用价值的操作经验。

    【严谨防污染铁律】
    1. 只相信客观因果（哪一步动作执行后导致画面跳错/无变化，以及哪一步换法后真的成功了）；绝不盲从执行器当时的猜想，如果执行器当时归因错误，请你按客观轨迹纠正！
    2. 严禁记录一次性死坐标（如“点 380,530”或“拖到 120,240”），必须写成跨分辨率可复用的相对视觉/交互规律（例如“在通知卡片文字区域内部居中偏右起手，短距离水平左拖，避开卡片外空白背景以防触发锁屏相机”）。
    3. 区分形态归属：
       - 若规律跟屏幕大小无关（如某 App 逻辑、返回/搜索入口），form_factor 填 "universal"；
       - 若规律仅适用于当前屏幕形态（如折叠屏展开大屏的分栏/窄列卡片/右侧灵动岛），form_factor 填当前形态（"expanded" 或 "compact"）。
    4. 若本次只是偶发网络抖动、机主临时取消、或没有可复用的通用规律，直接输出 {"should_save": false}。
    5. 只输出一个合法 JSON 对象，不要 Markdown 代码块，不要任何多余解释。

    【JSON 输出格式】
    {
      "should_save": true,
      "scope": "场景或App名（如 通知中心 / QQ邮箱 / 微信 / 通用，限12字）",
      "form_factor": "universal 或 compact 或 expanded",
      "trigger": "什么时候触发这条经验（如 清理单条通知，限18字）",
      "lesson": "25~85字精炼可执行经验或避坑要点（严禁出现具体数字坐标）",
      "source": "user_taught（机主中途口头教导）或 recovered（试错后换法成功）或 pitfall（失败/兜圈避坑）"
    }
    """

    /// 只有出现摩擦（无变化/失败/守卫提醒/兜圈）、任务失败、或机主中途口头纠偏时才触发复盘，常规一把过不浪费 token。
    static func shouldReflect(_ trajectory: TaskTrajectory) -> Bool {
        if !trajectory.steers.isEmpty && !trajectory.steps.isEmpty { return true }
        if !trajectory.succeeded && trajectory.steps.count >= 2 { return true }
        if trajectory.hadFriction && trajectory.steps.count >= 2 { return true }
        return false
    }

    static func buildPrompt(for trajectory: TaskTrajectory, existing: [ExperienceItem]) -> String {
        var lines = [String]()
        lines.append("当前屏幕形态：\(trajectory.formFactor.rawValue)（\(trajectory.formFactor.label)）")
        lines.append("机主指令：\(trajectory.command)")
        if !trajectory.steers.isEmpty {
            lines.append("机主中途口头补充/纠偏：\(trajectory.steers.joined(separator: "；"))")
        }
        lines.append("任务最终结果：\(trajectory.succeeded ? "成功完成" : "未完成/被守卫叫停")\(trajectory.closeoutReason.map { "（原因：\($0)）" } ?? "")")
        if !trajectory.finalReply.isEmpty {
            lines.append("最终回复：\(trajectory.finalReply)")
        }
        lines.append("客观动作轨迹：")
        for s in trajectory.steps.prefix(20) {
            let okText = s.ok ? "成功" : "失败"
            let changeText = s.screenChanged.map { $0 ? "画面有变化" : "画面无变化" } ?? "无画面对比"
            var row = "\(s.index). 动作：\(s.detail)｜执行：\(okText)｜结果：\(changeText)"
            if let note = s.toolNote, !note.isEmpty { row += "｜系统反馈：\(note)" }
            if let thought = s.thought, !thought.isEmpty { row += "｜当时思考：\(thought)" }
            if !s.warnings.isEmpty { row += "｜守卫提醒：\(s.warnings.joined(separator: " / "))" }
            lines.append(row)
        }
        if !existing.isEmpty {
            lines.append("本机已有相关经验（如已覆盖且无需补充请返回 should_save=false，如能修正/完善再输出）：")
            for item in existing.prefix(5) {
                lines.append("- \(item.compactLine)")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func parseDraft(_ raw: String, fallbackFormFactor: DeviceFormFactor) -> Draft? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            let stripped = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            text = stripped.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 兼容模型在 JSON 前后不小心夹杂多余字符的情况
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") {
            text = String(text[start...end])
        }
        guard let data = text.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (json["should_save"] as? Bool) == true else {
            return nil
        }
        let scope = (json["scope"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trigger = (json["trigger"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lesson = (json["lesson"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !scope.isEmpty, !trigger.isEmpty, lesson.count >= 10 else { return nil }

        let formRaw = (json["form_factor"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let formFactor = DeviceFormFactor(rawValue: formRaw) ?? fallbackFormFactor

        let srcRaw = (json["source"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let source = ExperienceSource(rawValue: srcRaw) ?? .pitfall

        return Draft(scope: scope, formFactor: formFactor, trigger: trigger, lesson: lesson, source: source)
    }

    static func reflect(
        trajectory: TaskTrajectory,
        existing: [ExperienceItem],
        setup: RouterSetup,
        apiKey: String,
        session: URLSession
    ) async -> Draft? {
        guard setup.provider == .doubao, !apiKey.isEmpty, shouldReflect(trajectory) else { return nil }
        let fastEndpoint = RouterModel.doubaoFastEndpoints[reflectorModelID]
        let model = (setup.fast && fastEndpoint != nil) ? fastEndpoint! : reflectorModelID
        var body: [String: Any] = [
            "model": model,
            "stream": false,
            "temperature": 0,
            "max_tokens": 420,
            "reasoning_effort": "low",
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": buildPrompt(for: trajectory, existing: existing)],
            ],
        ]
        if setup.fast, fastEndpoint != nil {
            body["service_tier"] = "fast"
        } else if fastEndpoint != nil {
            body["service_tier"] = "default"
        }

        var request = URLRequest(url: setup.provider.chatURL, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        request.httpBody = httpBody

        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else { return nil }
            return parseDraft(content, fallbackFormFactor: trajectory.formFactor)
        } catch {
            return nil
        }
    }
}
