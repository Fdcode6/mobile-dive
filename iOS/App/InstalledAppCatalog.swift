import Combine
import Foundation

/// All name sources share one namespace. A spelling collision always needs clarification.
struct InstalledAppIndex {
    enum Match: Equatable {
        case missing, unique(String), ambiguous([String])
    }

    private static let nicknames = [
        "telegram": ["电报", "TG", "纸飞机"], "shadowrocket": ["小火箭"],
        "quantumultx": ["圈X"], "x": ["推特", "Twitter"], "youtube": ["油管"],
        "chrome": ["谷歌浏览器"],
        "safari浏览器": ["Safari", "苹果浏览器", "自带浏览器", "苹果自带浏览器", "系统浏览器", "默认浏览器"],
        "safari": ["苹果浏览器", "自带浏览器", "苹果自带浏览器", "系统浏览器", "默认浏览器"],
        "testflight": ["TF"], "appstore": ["应用商店", "苹果商店", "软件商店"],
        "照片": ["相册", "系统相册", "自带相册", "图库"], "相机": ["照相机"],
        "bilibili": ["B站", "哔哩哔哩"], "哔哩哔哩": ["B站", "bilibili"],
        "instagram": ["INS"], "discord": ["DC"], "chatgpt": ["GPT"]
    ]
    let labels: [String]
    let userAliases: [String: [String]]
    private(set) var aliases = [String: [String]]()
    private var lookupIndex = [String: Set<String>]()

    static func key(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace }
    }

    init(_ names: [String] = [], userAliases: [String: [String]] = [:]) {
        labels = Set(names.filter(LaunchName.valid)).sorted()
        self.userAliases = userAliases
        var roots = [String: Set<String>]()
        for name in labels {
            let root = String(name.prefix { $0.isASCII && $0.isLetter })
            if root != name, root.count >= 5, root.lowercased() != "apple",
               let next = name.dropFirst(root.count).first, next.isWhitespace || !next.isASCII {
                roots[Self.key(root), default: []].insert(name)
            }
        }
        for name in labels {
            var automatic = Self.nicknames[Self.key(name)] ?? []
            let root = String(name.prefix { $0.isASCII && $0.isLetter })
            if roots[Self.key(root)] == [name], !automatic.contains(root) { automatic.append(root) }
            aliases[name] = automatic
            for spelling in [name] + automatic + (userAliases[name] ?? []) {
                lookupIndex[Self.key(spelling), default: []].insert(name)
            }
        }
    }

    func lookup(_ raw: String) -> Match {
        guard let targets = lookupIndex[Self.key(raw)], let first = targets.first else { return .missing }
        return targets.count == 1 ? .unique(first) : .ambiguous(targets.sorted())
    }

    static func trimmed(_ raw: String, removePrefix: Bool = true) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["一下", "我手机上的", "我手机里的", "我手机", "手机上的", "手机里的", "我的", "这个", "那个"] where removePrefix && name.hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if removePrefix, name.hasPrefix("我"), name.count >= 3 {
            name = String(name.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for suffix in ["应用", "软件"] where name.hasSuffix(suffix) { name.removeLast(suffix.count) }
        if name.lowercased().hasSuffix("app"), let before = name.dropLast(3).last,
           before.isWhitespace || AppNameMatcher.isCJK(before) { name.removeLast(3) }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func resolve(_ raw: String) -> Match {
        let original = lookup(raw)
        guard original == .missing else { return original }
        let withoutSuffix = Self.trimmed(raw, removePrefix: false)
        if withoutSuffix != raw {
            let match = lookup(withoutSuffix)
            if match != .missing { return match }
        }
        return lookup(Self.trimmed(raw))
    }

    func hotwords(wakeWord: String = VoiceTriggerChoice.wakeWord, memory: String = UserMemory.text) -> [String] {
        var list = VoiceTriggerChoice.hotwords(for: wakeWord)
        list += labels.flatMap { userAliases[$0] ?? [] }
        list += labels.filter { $0.count <= 32 && $0.filter { $0.isASCII && $0.isLetter }.count >= 2 }
        list += labels.flatMap { aliases[$0] ?? [] }
        list += AppNameMatcher.extractLatinTokens(from: memory)
        var seen = Set<String>()
        return Array(list.filter { seen.insert($0.lowercased()).inserted }.prefix(120))
    }
}

@MainActor final class InstalledAppCatalog: ObservableObject {
    static let shared = InstalledAppCatalog(file: URL.documentsDirectory.appendingPathComponent("xiaobai-app-catalog.json"))
    private struct Snapshot: Codable {
        var labels: [String]
        var updatedAt: Date?
        var userAliases: [String: [String]]
    }
    private let file: URL
    @Published private(set) var index = InstalledAppIndex()
    @Published private(set) var updatedAt: Date?
    @Published private(set) var saveFailed = false
    @Published var activeASR: (connection: UUID, words: [String])?
    var markedWords: Set<String> { Set((activeASR?.words ?? index.hotwords()).map { $0.lowercased() }) }
    private var refreshGeneration: UInt64 = 0

    init(file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Snapshot.self, from: data) {
            index = InstalledAppIndex(saved.labels, userAliases: saved.userAliases.filter { LaunchName.valid($0.key) }
                .mapValues { $0.filter(LaunchName.valid) })
            updatedAt = saved.updatedAt
        }
    }

    func beginRefresh() -> UInt64 {
        refreshGeneration += 1
        return refreshGeneration
    }

    func merge(_ labels: [String]?, generation: UInt64) {
        guard generation == refreshGeneration, let labels else { return }
        index = InstalledAppIndex(labels, userAliases: index.userAliases)
        updatedAt = Date()
        save()
    }

    /// Native reads can outlive cancellation. Only the caller can commit a timely result.
    func refresh(timeout: Duration? = nil, current: @escaping @MainActor () -> Bool,
                 read: @escaping @MainActor () async -> [String]?) async {
        guard current(), !Task.isCancelled else { return }
        let generation = beginRefresh()
        let (values, feed) = AsyncStream<[String]>.makeStream()
        let reader = Task {
            if let labels = await read() { feed.yield(labels) }
            feed.finish()
        }
        let timer = timeout.map { limit in Task {
            try? await Task.sleep(for: limit)
            feed.finish()
        }}
        defer { reader.cancel(); timer?.cancel() }
        for await labels in values {
            guard current(), !Task.isCancelled else { return }
            merge(labels, generation: generation)
            return
        }
    }

    func setAliases(_ values: [String], for name: String) {
        guard index.labels.contains(name) else { return }
        var aliases = index.userAliases
        var seen = Set<String>()
        let clean = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { LaunchName.valid($0) && $0.count <= 32 && seen.insert(InstalledAppIndex.key($0)).inserted }
        aliases[name] = clean.isEmpty ? nil : clean
        index = InstalledAppIndex(index.labels, userAliases: aliases)
        save()
    }

    func clearCache() {
        refreshGeneration += 1
        index = InstalledAppIndex(userAliases: index.userAliases)
        updatedAt = nil
        save()
    }

    private func save() {
        do {
            let snapshot = Snapshot(labels: index.labels, updatedAt: updatedAt, userAliases: index.userAliases)
            try JSONEncoder().encode(snapshot).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            saveFailed = false
        } catch { saveFailed = true }
    }
}
