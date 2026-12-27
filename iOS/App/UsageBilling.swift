import Foundation

/// 火山方舟与豆包语音 2.0 官方人民币费率引擎（单位：元）。
enum VolcPricing {
    /// 豆包语音合成 2.0（Vivi 2.0）官方固定单价：¥0.0003 / 字符（流式语音识别 2.0 在免费额度内计 ¥0）。
    static let ttsPerCharRMB: Double = 0.0003

    struct Rate: Equatable, Sendable {
        let inputPerMillion: Double
        let cachedInputPerMillion: Double
        let outputPerMillion: Double
        /// 仅 DeepSeek V4.1 Flash 分时段计费：true = 闲时半价，false = 工作日忙时，nil = 全天固定价。
        let isOffPeak: Bool?
    }

    static let beijingCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return cal
    }()

    /// DeepSeek 官方高峰时段定义：北京时间周一至周五 09:00–12:00、14:00–18:00；其余时段及周末全天均为闲时半价。
    static func isBeijingWorkdayPeak(at date: Date = Date()) -> Bool {
        let comps = beijingCalendar.dateComponents([.weekday, .hour], from: date)
        guard let weekday = comps.weekday, let hour = comps.hour else { return false }
        // Gregorian weekday: 1 = Sunday, 2 = Monday ... 6 = Friday, 7 = Saturday
        guard (2...6).contains(weekday) else { return false }
        return (9..<12).contains(hour) || (14..<18).contains(hour)
    }

    static func rate(for modelID: String, at date: Date = Date()) -> Rate {
        if modelID.hasPrefix("deepseek-v4-1-flash") {
            if isBeijingWorkdayPeak(at: date) {
                return Rate(inputPerMillion: 2.0, cachedInputPerMillion: 0.04, outputPerMillion: 8.0, isOffPeak: false)
            } else {
                return Rate(inputPerMillion: 1.0, cachedInputPerMillion: 0.02, outputPerMillion: 4.0, isOffPeak: true)
            }
        }
        if modelID.hasPrefix("doubao-seed-2-1-pro") {
            return Rate(inputPerMillion: 6.0, cachedInputPerMillion: 1.20, outputPerMillion: 30.0, isOffPeak: nil)
        }
        if modelID.hasPrefix("doubao-seed-2-2-turbo") {
            return Rate(inputPerMillion: 3.0, cachedInputPerMillion: 0.15, outputPerMillion: 15.0, isOffPeak: nil)
        }
        // 默认按 DeepSeek V4.1 Flash 计费（保留历史豆包账单费率兼容）
        if isBeijingWorkdayPeak(at: date) {
            return Rate(inputPerMillion: 2.0, cachedInputPerMillion: 0.04, outputPerMillion: 8.0, isOffPeak: false)
        } else {
            return Rate(inputPerMillion: 1.0, cachedInputPerMillion: 0.02, outputPerMillion: 4.0, isOffPeak: true)
        }
    }

    static func shortModelName(_ modelID: String) -> String {
        if modelID.hasPrefix("deepseek-v4-1-flash") { return "DeepSeek V4.1" }
        if modelID.hasPrefix("doubao-seed-2-2-turbo") { return "2.2 Turbo" }
        if modelID.hasPrefix("doubao-seed-2-1-pro") { return "2.1 Pro" }
        return modelID
    }

    static func displayModelName(_ modelID: String) -> String {
        if modelID.hasPrefix("deepseek-v4-1-flash") { return "DeepSeek V4.1 Flash" }
        if modelID.hasPrefix("doubao-seed-2-2-turbo") { return "Doubao-Seed 2.2 Turbo" }
        if modelID.hasPrefix("doubao-seed-2-1-pro") { return "Doubao-Seed 2.1 Pro" }
        return modelID
    }

    static func calculateStepCost(
        modelID: String,
        usage: ModelTokenUsage,
        at date: Date = Date()
    ) -> (costRMB: Double, savedByCacheRMB: Double, isOffPeak: Bool?) {
        let r = rate(for: modelID, at: date)
        let uncachedCost = Double(usage.uncachedPromptTokens) / 1_000_000.0 * r.inputPerMillion
        let cachedCost = Double(usage.cachedTokens) / 1_000_000.0 * r.cachedInputPerMillion
        let outputCost = Double(usage.completionTokens) / 1_000_000.0 * r.outputPerMillion
        let saved = Double(usage.cachedTokens) / 1_000_000.0 * max(0, r.inputPerMillion - r.cachedInputPerMillion)
        return (uncachedCost + cachedCost + outputCost, saved, r.isOffPeak)
    }

    static func ttsCharacters(_ text: String) -> Int {
        text.filter { !$0.isWhitespace }.count
    }

    static func ttsCost(characters: Int) -> Double {
        Double(max(0, characters)) * ttsPerCharRMB
    }

    /// 单轮气泡与计费小票金额格式化：小额精确到分/厘/毫，看得清每一轮真实差距。
    static func formatReceiptRMB(_ value: Double) -> String {
        if value <= 0.00005 { return "¥0.00" }
        if value < 0.01 { return String(format: "¥%.4f", value) }
        if value < 1.0 { return String(format: "¥%.3f", value) }
        return String(format: "¥%.2f", value)
    }

    /// 设置页与账单看板汇总金额格式化。
    static func formatSummaryRMB(_ value: Double) -> String {
        if value <= 0.00005 { return "¥0.00" }
        if value < 0.01 { return String(format: "¥%.3f", value) }
        return String(format: "¥%.2f", value)
    }

    static func formatTokens(_ count: Int) -> String {
        if count >= 10_000 {
            return String(format: "%.1f万", Double(count) / 10_000.0)
        }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: count)) ?? "\(count)"
    }
}

/// 单步大模型调用的计费明细。
struct TurnStepBill: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let stepIndex: Int
    var actionSummary: String
    let modelID: String
    let promptTokens: Int
    let cachedTokens: Int
    let completionTokens: Int
    let reasoningTokens: Int
    let isOffPeak: Bool?
    let costRMB: Double
    let savedByCacheRMB: Double

    init(
        id: UUID = UUID(),
        stepIndex: Int,
        actionSummary: String,
        modelID: String,
        usage: ModelTokenUsage,
        at date: Date = Date()
    ) {
        let calc = VolcPricing.calculateStepCost(modelID: modelID, usage: usage, at: date)
        self.id = id
        self.stepIndex = stepIndex
        self.actionSummary = actionSummary
        self.modelID = modelID
        self.promptTokens = usage.promptTokens
        self.cachedTokens = usage.cachedTokens
        self.completionTokens = usage.completionTokens
        self.reasoningTokens = usage.reasoningTokens
        self.isOffPeak = calc.isOffPeak
        self.costRMB = calc.costRMB
        self.savedByCacheRMB = calc.savedByCacheRMB
    }

    var modelShortName: String { VolcPricing.shortModelName(modelID) }
    var totalTokens: Int { promptTokens + completionTokens }
}

/// 一轮完整语音/文字指令的计费小票（同时挂在聊天气泡底部与设置页账单中心）。
struct TurnUsageReceipt: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let command: String
    let autoRouted: Bool
    var stepBills: [TurnStepBill]
    var actionSteps: Int
    var ttsCharacters: Int
    var ttsCostRMB: Double
    var notebookID: UUID?
    var resumableCheckpointID: UUID?
    var interruption: String?

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        command: String,
        autoRouted: Bool = false,
        stepBills: [TurnStepBill],
        actionSteps: Int,
        ttsCharacters: Int
    ) {
        self.id = id
        self.timestamp = timestamp
        self.command = command
        self.autoRouted = autoRouted
        self.stepBills = stepBills
        self.actionSteps = actionSteps
        self.ttsCharacters = max(0, ttsCharacters)
        self.ttsCostRMB = VolcPricing.ttsCost(characters: ttsCharacters)
    }

    var totalPromptTokens: Int { stepBills.reduce(0) { $0 + $1.promptTokens } }
    var totalCachedTokens: Int { stepBills.reduce(0) { $0 + $1.cachedTokens } }
    var totalCompletionTokens: Int { stepBills.reduce(0) { $0 + $1.completionTokens } }
    var totalReasoningTokens: Int { stepBills.reduce(0) { $0 + $1.reasoningTokens } }
    var totalTokens: Int { totalPromptTokens + totalCompletionTokens }

    var llmCostRMB: Double { stepBills.reduce(0) { $0 + $1.costRMB } }
    var totalCostRMB: Double { llmCostRMB + ttsCostRMB }
    var totalSavedByCacheRMB: Double { stepBills.reduce(0) { $0 + $1.savedByCacheRMB } }

    var cacheHitPercent: Int {
        guard totalPromptTokens > 0, totalCachedTokens > 0 else { return 0 }
        return Int((Double(totalCachedTokens) / Double(totalPromptTokens) * 100.0).rounded())
    }

    var distinctModelShortNames: [String] {
        var seen = [String]()
        for bill in stepBills {
            let name = bill.modelShortName
            if !seen.contains(name) { seen.append(name) }
        }
        return seen
    }

    var escalated: Bool { distinctModelShortNames.count > 1 }

    var modelsPathLabel: String {
        if stepBills.isEmpty { return "本机直达" }
        return distinctModelShortNames.joined(separator: " → ")
    }

    /// 供气泡窄胶囊展示的紧凑模型标签。
    var compactModelLabel: String {
        if stepBills.isEmpty { return "本机直达" }
        if distinctModelShortNames.count == 1 {
            return distinctModelShortNames[0]
        }
        let compactNames = distinctModelShortNames.map { name in
            name == "DeepSeek V4.1" ? "DeepSeek" : name
        }
        return compactNames.joined(separator: "→")
    }

    /// 首页聊天气泡底部单行小票文案（金额前置，确保窄屏也第一眼看清花费）。
    var cardBadgeText: String {
        let price = VolcPricing.formatReceiptRMB(totalCostRMB)
        if stepBills.isEmpty {
            return "\(price) · 本机直达"
        }
        let prefix = (autoRouted && escalated) ? "智能升档 \(compactModelLabel)" : compactModelLabel
        return "\(price) · \(prefix) · \(VolcPricing.formatTokens(totalTokens))"
    }
}

/// One receipt per invocation, including when continuing an existing notebook.
@MainActor final class TaskRun {
    let runID = UUID()
    let started = Date()
    let command: String
    let auto: Bool
    let store: TaskNotebookStore
    private let ledger: UsageLedgerStore
    private let publish: (TurnUsageReceipt) -> Void
    private(set) var settled = false
    private(set) var bills = [TurnStepBill]()
    var book: TaskNotebook?
    var budget = TaskBudget()
    var pending = false
    var completedReply = false
    var tts = 0
    private let previousSteps: Int

    init(command: String, auto: Bool = false, book: TaskNotebook?, store: TaskNotebookStore,
         ledger: UsageLedgerStore, publish: @escaping (TurnUsageReceipt) -> Void) {
        self.command = command
        self.auto = auto
        self.book = book
        self.store = store
        self.ledger = ledger
        self.publish = publish
        previousSteps = book?.checkpoint.steps ?? 0
        self.book?.checkpoint.status = .collecting
        self.book?.checkpoint.id = UUID()
    }

    var receipt: TurnUsageReceipt {
        TurnUsageReceipt(id: runID, timestamp: started, command: command, autoRouted: auto,
                         stepBills: bills, actionSteps: budget.executedSteps, ttsCharacters: tts)
    }

    var progressCue: String {
        budget.progressCueText(previousSteps: previousSteps, itemCount: book?.items.count ?? 0)
    }

    func addTTS(_ characters: Int) {
        guard !settled, characters > 0 else { return }
        tts += characters
        ledger.record(receipt)
    }

    func bill(_ usage: ModelTokenUsage, request: Int, model: String, summary: String) {
        guard !settled else { return }
        let bill = TurnStepBill(stepIndex: request, actionSummary: summary, modelID: model, usage: usage)
        if bills.last?.stepIndex == request { bills[bills.count - 1] = bill } else { bills.append(bill) }
        ledger.record(receipt)
    }

    func describe(_ request: Int, _ summary: String) {
        guard !settled, bills.last?.stepIndex == request else { return }
        bills[bills.count - 1].actionSummary = summary
    }

    func steer(_ text: String) {
        guard !settled, book != nil else { return }
        book?.checkpoint.goal += "（补充：\(text)）"
        persist()
    }

    func persist() {
        guard var value = book else { return }
        value.checkpoint.steps = previousSteps + budget.executedSteps
        book = value
        pending = store.save(value) == .pending
    }

    func record(_ step: ModelStep) -> TaskNotebook.Change {
        guard !settled else { return .init() }
        budget.executed()
        let change = book?.commit(toolCallID: step.id, arguments: step.arguments) ?? .init()
        if change.changed || budget.executedSteps == 1 || budget.executedSteps.isMultiple(of: 5) { persist() }
        return change
    }

    func finish(_ status: TaskCheckpoint.Status) {
        guard !settled else { return }
        settled = true
        var result = receipt
        if var value = book {
            value.checkpoint.status = completedReply ? .completed :
                (budget.executedSteps >= budget.hardMaxSteps ? .limitReached : status)
            book = value
            if value.checkpoint.resumable || !value.items.isEmpty {
                persist()
                result.notebookID = value.id
                if value.checkpoint.resumable {
                    result.resumableCheckpointID = value.checkpoint.id
                    let reason = value.checkpoint.status == .limitReached ? "已达 500 步上限" : "任务已暂停"
                    result.interruption = "\(reason)，已记 \(value.items.count) 条，可继续任务。"
                }
            } else if store.entries.contains(where: { $0.id == value.id }) {
                persist()
                pending = store.delete(value.id) == .pending
            }
        }
        if book == nil && status == .paused { result.interruption = "任务已中断。" }
        if pending { result.interruption = (result.interruption ?? "") + "记录仅暂存在内存，解锁后将重试保存。" }
        ledger.record(result)
        publish(result)
    }
}

/// 本地持久化用量与账单中心（保存在 Documents/xiaobai-billing.json）。
@MainActor final class UsageLedgerStore: ObservableObject {
    static let shared = UsageLedgerStore()

    struct PeriodSummary: Equatable, Sendable {
        var turns: Int = 0
        var totalTokens: Int = 0
        var cachedTokens: Int = 0
        var ttsCharacters: Int = 0
        var costRMB: Double = 0
        var savedByCacheRMB: Double = 0
    }

    struct SourceBreakdownItem: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let callsOrCharsLabel: String
        let costRMB: Double
        let share: Double
    }

    private struct ArchivedBucket: Codable, Equatable, Sendable {
        var calls: Int = 0
        var tokens: Int = 0
        var costRMB: Double = 0
    }

    private struct PersistedPayload: Codable {
        var receipts: [TurnUsageReceipt]
        var archivedTurns: Int = 0
        var archivedTokens: Int = 0
        var archivedCachedTokens: Int = 0
        var archivedTTSCharacters: Int = 0
        var archivedTTSCostRMB: Double = 0
        var archivedCostRMB: Double = 0
        var archivedSavedByCacheRMB: Double = 0
        var archivedModels: [String: ArchivedBucket] = [:]
    }

    @Published private(set) var receipts: [TurnUsageReceipt] = []
    private var archivedTurns: Int = 0
    private var archivedTokens: Int = 0
    private var archivedCachedTokens: Int = 0
    private var archivedTTSCharacters: Int = 0
    private var archivedTTSCostRMB: Double = 0
    private var archivedCostRMB: Double = 0
    private var archivedSavedByCacheRMB: Double = 0
    private var archivedModels: [String: ArchivedBucket] = [:]

    private let persistEnabled: Bool
    private var needsFlush = false
    func flushIfNeeded() { if needsFlush { trimAndSave() } }
    private let fileURL: URL
    private static let maxReceipts = 500

    init(persist: Bool = true, filename: String = "xiaobai-billing.json", directory: URL = .documentsDirectory) {
        self.persistEnabled = persist
        self.fileURL = directory.appending(path: filename)
        if persist { load() }
    }

    func record(_ receipt: TurnUsageReceipt) {
        if let idx = receipts.firstIndex(where: { $0.id == receipt.id }) {
            receipts[idx] = receipt
        } else {
            receipts.insert(receipt, at: 0)
        }
        trimAndSave()
    }

    func todaySummary(now: Date = Date()) -> PeriodSummary {
        let cal = VolcPricing.beijingCalendar
        return summarize(receipts.filter { cal.isDate($0.timestamp, inSameDayAs: now) })
    }

    func yesterdaySummary(now: Date = Date()) -> PeriodSummary {
        let cal = VolcPricing.beijingCalendar
        guard let yesterday = cal.date(byAdding: .day, value: -1, to: now) else { return PeriodSummary() }
        return summarize(receipts.filter { cal.isDate($0.timestamp, inSameDayAs: yesterday) })
    }

    func thisMonthSummary(now: Date = Date()) -> PeriodSummary {
        let cal = VolcPricing.beijingCalendar
        let target = cal.dateComponents([.year, .month], from: now)
        return summarize(receipts.filter {
            let comps = cal.dateComponents([.year, .month], from: $0.timestamp)
            return comps.year == target.year && comps.month == target.month
        })
    }

    var lifetimeSummary: PeriodSummary {
        var s = summarize(receipts)
        s.turns += archivedTurns
        s.totalTokens += archivedTokens
        s.cachedTokens += archivedCachedTokens
        s.ttsCharacters += archivedTTSCharacters
        s.costRMB += archivedCostRMB
        s.savedByCacheRMB += archivedSavedByCacheRMB
        return s
    }

    func sourceBreakdown() -> [SourceBreakdownItem] {
        let orderedModelIDs = [
            "deepseek-v4-1-flash-261214",
            "doubao-seed-2-2-turbo-261215",
        ]
        var buckets = archivedModels
        for receipt in receipts {
            for step in receipt.stepBills {
                let key = orderedModelIDs.first(where: { step.modelID.hasPrefix($0.prefix(20)) }) ?? step.modelID
                var b = buckets[key] ?? ArchivedBucket()
                b.calls += 1
                b.tokens += step.totalTokens
                b.costRMB += step.costRMB
                buckets[key] = b
            }
        }
        let ttsChars = archivedTTSCharacters + receipts.reduce(0) { $0 + $1.ttsCharacters }
        let ttsCost = archivedTTSCostRMB + receipts.reduce(0) { $0 + $1.ttsCostRMB }
        let grandTotal = max(0.000001, buckets.values.reduce(0) { $0 + $1.costRMB } + ttsCost)

        var items = [SourceBreakdownItem]()
        for mid in orderedModelIDs {
            let b = buckets.removeValue(forKey: mid) ?? ArchivedBucket()
            items.append(SourceBreakdownItem(
                id: mid,
                title: VolcPricing.displayModelName(mid),
                callsOrCharsLabel: "\(b.calls) 步 · \(VolcPricing.formatTokens(b.tokens)) tokens",
                costRMB: b.costRMB,
                share: min(1, max(0, b.costRMB / grandTotal))
            ))
        }
        for (otherID, b) in buckets.sorted(by: { $0.value.costRMB > $1.value.costRMB }) where b.calls > 0 {
            items.append(SourceBreakdownItem(
                id: otherID,
                title: VolcPricing.displayModelName(otherID),
                callsOrCharsLabel: "\(b.calls) 步 · \(VolcPricing.formatTokens(b.tokens)) tokens",
                costRMB: b.costRMB,
                share: min(1, max(0, b.costRMB / grandTotal))
            ))
        }
        items.append(SourceBreakdownItem(
            id: "vivi-tts-2.0",
            title: "Vivi 2.0 语音播报",
            callsOrCharsLabel: "\(ttsChars) 字符 · ¥0.0003/字",
            costRMB: ttsCost,
            share: min(1, max(0, ttsCost / grandTotal))
        ))
        return items
    }

    func settingsSubtitle(now: Date = Date()) -> String {
        let life = lifetimeSummary
        guard life.turns > 0 else { return "查看每轮 Token 消耗与实时花费账单" }
        let today = todaySummary(now: now)
        return "今日 \(VolcPricing.formatSummaryRMB(today.costRMB)) · 累计 \(VolcPricing.formatSummaryRMB(life.costRMB))（共 \(life.turns) 轮）"
    }

    func clearAll() {
        receipts.removeAll()
        archivedTurns = 0
        archivedTokens = 0
        archivedCachedTokens = 0
        archivedTTSCharacters = 0
        archivedTTSCostRMB = 0
        archivedCostRMB = 0
        archivedSavedByCacheRMB = 0
        archivedModels.removeAll()
        if persistEnabled {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func summarize(_ list: [TurnUsageReceipt]) -> PeriodSummary {
        var s = PeriodSummary()
        s.turns = list.count
        for r in list {
            s.totalTokens += r.totalTokens
            s.cachedTokens += r.totalCachedTokens
            s.ttsCharacters += r.ttsCharacters
            s.costRMB += r.totalCostRMB
            s.savedByCacheRMB += r.totalSavedByCacheRMB
        }
        return s
    }

    private func trimAndSave() {
        if receipts.count > Self.maxReceipts {
            let overflow = receipts.suffix(from: Self.maxReceipts)
            for r in overflow {
                archivedTurns += 1
                archivedTokens += r.totalTokens
                archivedCachedTokens += r.totalCachedTokens
                archivedTTSCharacters += r.ttsCharacters
                archivedTTSCostRMB += r.ttsCostRMB
                archivedCostRMB += r.totalCostRMB
                archivedSavedByCacheRMB += r.totalSavedByCacheRMB
                for step in r.stepBills {
                    var b = archivedModels[step.modelID] ?? ArchivedBucket()
                    b.calls += 1
                    b.tokens += step.totalTokens
                    b.costRMB += step.costRMB
                    archivedModels[step.modelID] = b
                }
            }
            receipts = Array(receipts.prefix(Self.maxReceipts))
        }
        guard persistEnabled else { return }
        let payload = PersistedPayload(
            receipts: receipts,
            archivedTurns: archivedTurns,
            archivedTokens: archivedTokens,
            archivedCachedTokens: archivedCachedTokens,
            archivedTTSCharacters: archivedTTSCharacters,
            archivedTTSCostRMB: archivedTTSCostRMB,
            archivedCostRMB: archivedCostRMB,
            archivedSavedByCacheRMB: archivedSavedByCacheRMB,
            archivedModels: archivedModels
        )
        do {
            #if os(iOS)
            let options: Data.WritingOptions = [.atomic, .completeFileProtection]
            #else
            let options: Data.WritingOptions = [.atomic]
            #endif
            try JSONEncoder().encode(payload).write(to: fileURL, options: options)
            needsFlush = false
        } catch { needsFlush = true }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(PersistedPayload.self, from: data)
        else { return }
        receipts = decoded.receipts
        archivedTurns = decoded.archivedTurns
        archivedTokens = decoded.archivedTokens
        archivedCachedTokens = decoded.archivedCachedTokens
        archivedTTSCharacters = decoded.archivedTTSCharacters
        archivedTTSCostRMB = decoded.archivedTTSCostRMB
        archivedCostRMB = decoded.archivedCostRMB
        archivedSavedByCacheRMB = decoded.archivedSavedByCacheRMB
        archivedModels = decoded.archivedModels
    }
}
