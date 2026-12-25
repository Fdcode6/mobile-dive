import Foundation

/// 手机屏幕形态标签：让经验在直板机（iPhone 17）与折叠屏展开态之间自动隔离或通用共享。
enum DeviceFormFactor: String, Codable, CaseIterable, Identifiable, Sendable {
    case universal
    case compact
    case expanded

    var id: String { rawValue }

    var label: String {
        switch self {
        case .universal: return "通用"
        case .compact: return "直板/小屏"
        case .expanded: return "折叠展开"
        }
    }

    /// 根据是否折叠屏与当前画面宽高比识别屏幕形态（展开大屏宽高比 < 1.65，直板/外屏 ≥ 1.65）。
    static func detect(folds: Bool, size: (Double, Double)) -> DeviceFormFactor {
        guard folds else { return .compact }
        let w = size.0, h = size.1
        if w > 0, h > 0 {
            let ratio = max(w, h) / max(1, min(w, h))
            return ratio < 1.65 ? .expanded : .compact
        }
        return .expanded
    }

    func matches(current: DeviceFormFactor) -> Bool {
        self == .universal || current == .universal || self == current
    }
}

/// 单条执行步骤的详细记录（供排查日志界面与后台复盘共用）。
struct ExecutionLogStep: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let index: Int
    let timestamp: Date
    let action: String
    let detail: String
    let thought: String?
    let ok: Bool
    let toolNote: String?
    var screenChanged: Bool?
    var warnings: [String]
    let boosted: Bool

    init(
        id: UUID = UUID(),
        index: Int,
        timestamp: Date = Date(),
        action: String,
        detail: String,
        thought: String? = nil,
        ok: Bool,
        toolNote: String? = nil,
        screenChanged: Bool? = nil,
        warnings: [String] = [],
        boosted: Bool = false
    ) {
        self.id = id
        self.index = index
        self.timestamp = timestamp
        self.action = action
        self.detail = detail
        self.thought = thought
        self.ok = ok
        self.toolNote = toolNote
        self.screenChanged = screenChanged
        self.warnings = warnings
        self.boosted = boosted
    }
}

/// 一轮完整任务的详细执行轨迹（包含规划、注入的经验、每步坐标与思考、守卫提醒与后台复盘结果）。
struct ExecutionLogRun: Codable, Identifiable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case running
        case succeeded
        case closeout
        case cancelled
        case failed

        var label: String {
            switch self {
            case .running: return "执行中"
            case .succeeded: return "已完成"
            case .closeout: return "守卫止损"
            case .cancelled: return "已中断"
            case .failed: return "异常结束"
            }
        }
    }

    let id: UUID
    let startedAt: Date
    var endedAt: Date?
    let command: String
    var steers: [String]
    let modelName: String
    let formFactor: DeviceFormFactor
    let screenSizeText: String
    var retrievedExperiences: [String]
    var planBrief: String?
    var planElapsed: Double?
    var steps: [ExecutionLogStep]
    var status: Status
    var closeoutReason: String?
    var finalReply: String
    var reflectionNote: String?

    init(
        id: UUID = UUID(),
        startedAt: Date = Date(),
        endedAt: Date? = nil,
        command: String,
        steers: [String] = [],
        modelName: String,
        formFactor: DeviceFormFactor,
        screenSizeText: String = "",
        retrievedExperiences: [String] = [],
        planBrief: String? = nil,
        planElapsed: Double? = nil,
        steps: [ExecutionLogStep] = [],
        status: Status = .running,
        closeoutReason: String? = nil,
        finalReply: String = "",
        reflectionNote: String? = nil
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.command = command
        self.steers = steers
        self.modelName = modelName
        self.formFactor = formFactor
        self.screenSizeText = screenSizeText
        self.retrievedExperiences = retrievedExperiences
        self.planBrief = planBrief
        self.planElapsed = planElapsed
        self.steps = steps
        self.status = status
        self.closeoutReason = closeoutReason
        self.finalReply = finalReply
        self.reflectionNote = reflectionNote
    }

    var durationSeconds: Double? {
        guard let endedAt else { return nil }
        return max(0, endedAt.timeIntervalSince(startedAt))
    }
}

/// 本机详细执行与排查日志存储（保留最近 50 轮任务，供「执行与排查日志」界面浏览与一键导出）。
@MainActor final class ExecutionLogStore: ObservableObject {
    static let shared = ExecutionLogStore()

    @Published private(set) var runs: [ExecutionLogRun] = []

    private let fileURL: URL
    private let persistEnabled: Bool
    private static let maxRuns = 50

    init(persist: Bool = true, filename: String = "xiaobai-exec-logs.json") {
        self.persistEnabled = persist
        self.fileURL = URL.documentsDirectory.appending(path: filename)
        if persist { load() }
    }

    @discardableResult
    func startRun(
        id: UUID = UUID(),
        command: String,
        modelName: String,
        formFactor: DeviceFormFactor,
        screenSizeText: String,
        retrievedExperiences: [String] = []
    ) -> UUID {
        let run = ExecutionLogRun(
            id: id,
            command: command,
            modelName: modelName,
            formFactor: formFactor,
            screenSizeText: screenSizeText,
            retrievedExperiences: retrievedExperiences
        )
        runs.insert(run, at: 0)
        trimAndSave()
        return run.id
    }

    func updatePlan(runID: UUID, brief: String, elapsed: Double) {
        guard let idx = runs.firstIndex(where: { $0.id == runID }) else { return }
        runs[idx].planBrief = brief
        runs[idx].planElapsed = elapsed
        save()
    }

    func appendSteer(runID: UUID, text: String) {
        guard let idx = runs.firstIndex(where: { $0.id == runID }) else { return }
        runs[idx].steers.append(text)
        save()
    }

    @discardableResult
    func appendStep(runID: UUID, step: ExecutionLogStep) -> UUID? {
        guard let idx = runs.firstIndex(where: { $0.id == runID }) else { return nil }
        runs[idx].steps.append(step)
        if runs[idx].steps.count.isMultiple(of: 5) { save() }
        return step.id
    }

    func updateStepFeedback(runID: UUID, stepID: UUID, screenChanged: Bool, warnings: [String]) {
        guard let idx = runs.firstIndex(where: { $0.id == runID }),
              let stepIdx = runs[idx].steps.firstIndex(where: { $0.id == stepID }) else { return }
        runs[idx].steps[stepIdx].screenChanged = screenChanged
        if !warnings.isEmpty {
            runs[idx].steps[stepIdx].warnings.append(contentsOf: warnings)
        }
        if runs[idx].steps.count.isMultiple(of: 5) { save() }
    }

    func finishRun(
        runID: UUID,
        status: ExecutionLogRun.Status,
        finalReply: String,
        closeoutReason: String? = nil
    ) {
        guard let idx = runs.firstIndex(where: { $0.id == runID }) else { return }
        runs[idx].endedAt = Date()
        runs[idx].status = status
        runs[idx].finalReply = finalReply
        runs[idx].closeoutReason = closeoutReason
        save()
    }

    func setReflectionNote(runID: UUID, note: String) {
        guard let idx = runs.firstIndex(where: { $0.id == runID }) else { return }
        runs[idx].reflectionNote = note
        save()
    }

    func deleteRun(_ id: UUID) {
        runs.removeAll { $0.id == id }
        save()
    }

    func clearAll() {
        runs.removeAll()
        if persistEnabled {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    func formatRun(_ run: ExecutionLogRun) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var lines = [String]()
        let durText = run.durationSeconds.map { String(format: "%.1fs", $0) } ?? "进行中"
        lines.append("【\(run.status.label)】\(f.string(from: run.startedAt))（耗时 \(durText)）")
        lines.append("指令：\(run.command)")
        if !run.steers.isEmpty {
            lines.append("中途补充：\(run.steers.joined(separator: "；"))")
        }
        let sizePart = run.screenSizeText.isEmpty ? "" : " · \(run.screenSizeText)"
        lines.append("环境：\(run.modelName) · \(run.formFactor.label)\(sizePart)")
        if !run.retrievedExperiences.isEmpty {
            lines.append("命中历史经验：")
            for exp in run.retrievedExperiences { lines.append("  - \(exp)") }
        }
        if let brief = run.planBrief, !brief.isEmpty {
            let planTime = run.planElapsed.map { String(format: " (%.2fs)", $0) } ?? ""
            lines.append("前置任务简报\(planTime)：\n\(brief)")
        }
        if !run.steps.isEmpty {
            lines.append("执行轨迹（共 \(run.steps.count) 步）：")
            for s in run.steps {
                let statusTag = s.ok ? "✓" : "✗"
                let boostTag = s.boosted ? "[升档]" : ""
                let changeTag: String
                if let changed = s.screenChanged {
                    changeTag = changed ? " [画面变化]" : " [画面无变化]"
                } else {
                    changeTag = ""
                }
                lines.append("  \(s.index). [\(statusTag)]\(boostTag) \(s.detail)\(changeTag)")
                if let thought = s.thought, !thought.isEmpty {
                    lines.append("     思考：\(thought)")
                }
                if let note = s.toolNote, !note.isEmpty {
                    lines.append("     反馈：\(note)")
                }
                for w in s.warnings {
                    lines.append("     守卫：\(w)")
                }
            }
        }
        if let reason = run.closeoutReason, !reason.isEmpty {
            lines.append("止损原因：\(reason)")
        }
        if !run.finalReply.isEmpty {
            lines.append("最终回复：\(run.finalReply)")
        }
        if let reflection = run.reflectionNote, !reflection.isEmpty {
            lines.append("自学习复盘：\(reflection)")
        }
        return lines.joined(separator: "\n")
    }

    func exportAll(limit: Int = 20) -> String {
        runs.prefix(limit).map { formatRun($0) }.joined(separator: "\n\n====================\n\n")
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ExecutionLogRun].self, from: data) else { return }
        runs = decoded.map { run in
            var copy = run
            if copy.status == .running { copy.status = .cancelled }
            return copy
        }
    }

    private func trimAndSave() {
        if runs.count > Self.maxRuns {
            runs = Array(runs.prefix(Self.maxRuns))
        }
        save()
    }

    private func save() {
        guard persistEnabled else { return }
        if let data = try? JSONEncoder().encode(runs) {
            try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        }
    }
}
