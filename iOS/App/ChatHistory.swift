import Foundation

/// 单一主时间线的本地持久化对话记录（类似豆包 / 微信单聊，保存在本机 Documents）。
@MainActor final class ChatHistory: ObservableObject {
    struct Entry: Codable, Identifiable, Equatable {
        enum Role: String, Codable {
            case user
            case assistant
            case system
        }

        let id: UUID
        let role: Role
        var text: String
        var steps: [String]
        var receipt: TurnUsageReceipt?
        var notebookID: UUID?
        var resumableCheckpointID: UUID?
        var isDraft: Bool
        let createdAt: Date

        init(
            id: UUID = UUID(),
            role: Role,
            text: String,
            steps: [String] = [],
            receipt: TurnUsageReceipt? = nil,
            isDraft: Bool = false,
            createdAt: Date = Date()
        ) {
            self.id = id
            self.role = role
            self.text = text
            self.steps = steps
            self.receipt = receipt
            self.isDraft = isDraft
            self.createdAt = createdAt
        }
    }

    @Published private(set) var entries: [Entry] = []

    private var activeUserID: UUID?
    private var activeAssistantID: UUID?
    private var lastTurnAssistantID: UUID?
    private let fileURL: URL
    private let persistEnabled: Bool
    private var needsFlush = false
    func flushIfNeeded() { if needsFlush { trimAndSave() } }
    private static let maxEntries = 400

    init(persist: Bool = true, filename: String = "xiaobai-chat.json") {
        self.persistEnabled = persist
        self.fileURL = URL.documentsDirectory.appending(path: filename)
        if persist { load() }
    }

    /// 实时更新用户正在说的话（流式草稿）。
    func updateUserDraft(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let id = activeUserID, let idx = entries.lastIndex(where: { $0.id == id }) {
            entries[idx].text = text
            entries[idx].isDraft = true
        } else {
            let entry = Entry(role: .user, text: text, isDraft: true)
            activeUserID = entry.id
            entries.append(entry)
        }
    }

    /// 丢弃未定稿的临时用户识别草稿（例如被唤醒词守卫忽略的环境杂音，避免界面残留“识别中...”）。
    func discardUserDraft() {
        guard let id = activeUserID, let idx = entries.lastIndex(where: { $0.id == id }) else { return }
        if entries[idx].isDraft {
            entries.remove(at: idx)
        }
        activeUserID = nil
    }

    /// 用户说完一句（或手动发送文字），定稿用户气泡并准备下一条 AI 回复槽位。
    func commitUser(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let id = activeUserID, let idx = entries.lastIndex(where: { $0.id == id }) {
            entries[idx].text = text
            entries[idx].isDraft = false
        } else {
            let entry = Entry(role: .user, text: text, isDraft: false)
            entries.append(entry)
        }
        activeUserID = nil
        activeAssistantID = nil
        lastTurnAssistantID = nil
        trimAndSave()
    }

    /// 记录 AI 本轮执行的真实操作步骤（跳过重复的“思考中”占位文案）。
    func appendStep(_ raw: String) {
        let step = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !step.isEmpty else { return }
        let clean = step.hasSuffix("…") ? String(step.dropLast()) : step
        let isThinkingNoise = clean.contains("思考中") || clean.contains("画面变动") || clean.contains("理解任务")
        let idx = ensureAssistantEntry()
        if !isThinkingNoise {
            if entries[idx].steps.last != clean {
                entries[idx].steps.append(clean)
            }
        }
    }

    /// 记录 AI 的最终回复文本。
    func commitAssistant(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let idx = ensureAssistantEntry()
        entries[idx].text = text
        entries[idx].isDraft = false
        lastTurnAssistantID = entries[idx].id
        activeAssistantID = nil
        trimAndSave()
    }

    /// 将本轮精确 Token 与花费计费小票挂载到当前 AI 回复卡片上。
    func attachReceipt(_ receipt: TurnUsageReceipt) {
        let target = activeAssistantID ?? lastTurnAssistantID
        let idx = entries.lastIndex { $0.receipt?.id == receipt.id }
            ?? entries.lastIndex { $0.id == target && $0.receipt == nil }
            ?? ensureAssistantEntry()
        entries[idx].receipt = receipt
        entries[idx].notebookID = receipt.notebookID
        entries[idx].resumableCheckpointID = receipt.resumableCheckpointID
        if let interruption = receipt.interruption {
            if entries[idx].text.isEmpty { entries[idx].text = interruption }
            else if !entries[idx].text.contains(interruption) { entries[idx].text += "\n" + interruption }
            entries[idx].isDraft = false
            if activeAssistantID == entries[idx].id { activeAssistantID = nil }
        }
        trimAndSave()
    }

    /// 本轮执行结束：如果 AI 仅做了点击/打开等操作未调用 reply，也收口保留步骤记录。
    func finishAssistantTurn(interrupted: Bool = false) {
        guard let id = activeAssistantID, let idx = entries.lastIndex(where: { $0.id == id }) else { return }
        entries[idx].isDraft = false
        if entries[idx].text.isEmpty {
            if entries[idx].steps.isEmpty {
                entries.remove(at: idx)
            } else {
                entries[idx].text = interrupted ? "任务已中断" : "已完成操作"
            }
        }
        activeAssistantID = nil
        trimAndSave()
    }

    /// 通话开始/结束等轻提示。
    func appendSystem(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if entries.last?.role == .system && entries.last?.text == text { return }
        entries.append(Entry(role: .system, text: text))
        trimAndSave()
    }

    /// 通话结束时清理未定稿草稿状态并持久化。
    func finalizeSession() {
        if let id = activeUserID, let idx = entries.lastIndex(where: { $0.id == id }) {
            entries[idx].isDraft = false
        }
        activeUserID = nil
        finishAssistantTurn(interrupted: true)
        trimAndSave()
    }

    func deleteEntry(_ id: UUID) {
        if activeUserID == id { activeUserID = nil }
        if activeAssistantID == id { activeAssistantID = nil }
        entries.removeAll { $0.id == id }
        trimAndSave()
    }

    func keepRecent(_ count: Int) {
        guard count > 0, entries.count > count else { return }
        entries = Array(entries.suffix(count))
        if let u = activeUserID, !entries.contains(where: { $0.id == u }) { activeUserID = nil }
        if let a = activeAssistantID, !entries.contains(where: { $0.id == a }) { activeAssistantID = nil }
        trimAndSave()
    }

    func exportText() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return entries.map { entry in
            let time = f.string(from: entry.createdAt)
            switch entry.role {
            case .user:
                return "[\(time)] 我：\(entry.text)"
            case .assistant:
                let stepNote = entry.steps.isEmpty ? "" : "（步骤：\(entry.steps.joined(separator: " → "))）\n"
                let billNote = entry.receipt.map { "\n（计费：\($0.cardBadgeText)）" } ?? ""
                return "[\(time)] 小白助手：\(stepNote)\(entry.text)\(billNote)"
            case .system:
                return "[\(time)] — \(entry.text) —"
            }
        }.joined(separator: "\n\n")
    }

    func clearAll() {
        activeUserID = nil
        activeAssistantID = nil
        lastTurnAssistantID = nil
        entries.removeAll()
        if persistEnabled {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func ensureAssistantEntry() -> Int {
        if let id = activeAssistantID, let idx = entries.lastIndex(where: { $0.id == id }) {
            lastTurnAssistantID = id
            return idx
        }
        let entry = Entry(role: .assistant, text: "", steps: [], isDraft: true)
        activeAssistantID = entry.id
        lastTurnAssistantID = entry.id
        entries.append(entry)
        return entries.count - 1
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([Entry].self, from: data)
        else { return }
        entries = decoded.map { item in
            var copy = item
            copy.isDraft = false
            return copy
        }
    }

    private func trimAndSave() {
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
        guard persistEnabled else { return }
        let clean = entries.map { item -> Entry in
            var copy = item
            copy.isDraft = false
            return copy
        }
        do {
            #if os(iOS)
            let options: Data.WritingOptions = [.atomic, .completeFileProtection]
            #else
            let options: Data.WritingOptions = [.atomic]
            #endif
            try JSONEncoder().encode(clean).write(to: fileURL, options: options)
            needsFlush = false
        } catch { needsFlush = true }
    }
}
