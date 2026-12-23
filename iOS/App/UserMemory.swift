import Foundation

/// 用户在设置页填写的个人偏好与常用信息（纯本地保存，按需在任务开局注入）。
enum UserMemory {
    static let storageKey = "xiaobai.userMemory"
    static let maxCharacters = 600

    static var text: String {
        get { UserDefaults.standard.string(forKey: storageKey) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(String(trimmed.prefix(maxCharacters)), forKey: storageKey)
        }
    }

    static func formattedBlock(_ raw: String? = nil) -> String? {
        let value = (raw ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let clipped = String(value.prefix(maxCharacters))
        return "【用户偏好记忆（若与当前口头指令冲突，以当前指令为准）】\n\(clipped)"
    }
}
