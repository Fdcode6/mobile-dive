import Foundation

/// 语音唤醒与触发模式设置（持久化在本机 UserDefaults）。
enum VoiceTriggerChoice {
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        /// 推荐默认：每次指令必须先喊唤醒词（单喊名字后给 12 秒说完指令），收到指令开干立刻落锁，干完安静待命。
        case wakeStrict
        /// 连续追问：平时需喊唤醒词，任务汇报后额外给 12 秒追问窗（收到追问同样立刻落锁）。
        case wakeFollowUp
        /// 自由对话：无需唤醒词，随时开口直接下达指令（适合独处安静环境）。
        case freeTalk

        var id: String { rawValue }

        var title: String {
            switch self {
            case .wakeStrict: return "单次唤醒指令（推荐）"
            case .wakeFollowUp: return "唤醒词 + 12 秒连续追问"
            case .freeTalk: return "自由对话模式"
            }
        }

        var subtitle: String {
            switch self {
            case .wakeStrict: return "喊「\(VoiceTriggerChoice.wakeWord)」后 12 秒内说指令，收到即落锁，下次需重新叫名"
            case .wakeFollowUp: return "平时喊「\(VoiceTriggerChoice.wakeWord)」触发，汇报完 12 秒内可顺口追问，收到即落锁"
            case .freeTalk: return "无需喊名字，随时说话直接执行（适合安静独处）"
            }
        }
    }

    /// 说话停顿与断句宽容度设置：控制豆包云端 VAD 判停窗口及本地“未说完句尾”智能续接等待时长。
    enum SpeechPause: String, CaseIterable, Identifiable, Sendable {
        case compact
        case relaxed
        case long

        var id: String { rawValue }

        var title: String {
            switch self {
            case .compact: return "标准"
            case .relaxed: return "从容（推荐）"
            case .long: return "超长"
            }
        }

        var shortTitle: String {
            switch self {
            case .compact: return "标准"
            case .relaxed: return "从容"
            case .long: return "超长"
            }
        }

        var note: String {
            switch self {
            case .compact: return "说完约 1.2 秒响应，半截句自动等足 2.2 秒，干脆利落"
            case .relaxed: return "说完约 1.5 秒响应，半截句自动等足 2.9 秒，换气想词不抢话"
            case .long: return "说完约 2.1 秒响应，半截句自动等足 3.9 秒，慢速长句也稳接"
            }
        }

        /// 豆包流式 ASR 云端静音判停窗口（毫秒）。
        var endWindowMs: Int {
            switch self {
            case .compact: return 1050
            case .relaxed: return 1350
            case .long: return 1750
            }
        }

        /// 豆包流式 ASR 强制切语音时长（毫秒）。
        var forceToSpeechMs: Int {
            switch self {
            case .compact: return 800
            case .relaxed: return 950
            case .long: return 1200
            }
        }

        /// 本地收到云端定稿后的完整句快速二遍纠错窗口（秒）：云端已等足静音判停，完整句仅做极短二遍精修缓冲即立即响应，不叠加环境音拖延。
        var completeHoldSeconds: Double {
            switch self {
            case .compact: return 0.15
            case .relaxed: return 0.18
            case .long: return 0.30
            }
        }

        /// 本地检测到句尾停在“看一下我的 / 然后 / 先… / 输入 / 发给”等未完悬空词时的延长续接窗口（秒）。
        var incompleteHoldSeconds: Double {
            switch self {
            case .compact: return 1.15
            case .relaxed: return 1.55
            case .long: return 2.15
            }
        }
    }

    static let modeKey = "xiaobai.voiceTriggerMode.v2"
    static let wakeWordKey = "xiaobai.wakeWord"
    static let chimeKey = "xiaobai.chimeEnabled"
    static let speechPauseKey = "xiaobai.speechPause"
    static let defaultWakeWord = "小白"
    static let followUpSeconds: Double = 12.0
    static let wakePromptSeconds: Double = 12.0

    /// 内置精选高辨识度唤醒词预设（自带专属纠错表 + ASR 原生热词增强）。
    static let presets: [String] = [
        "小白",
        "小白助手",
        "小爱同学",
        "你好小白",
        "贾维斯",
    ]

    /// 常见 ASR 误识别专属纠错别名表（针对高频内置唤醒词及收尾短称呼做定向兜底）。
    static let presetCorrections: [String: [String]] = [
        "小白": ["晓白", "小百", "肖白", "萧白", "小柏", "小白助手"],
        "小白助手": ["晓白助手", "小百助手", "小白猪手", "小白主手", "肖白助手"],
        "小白同学": ["晓白同学", "小百同学", "小白童鞋", "肖白同学"],
        "小爱同学": ["小艾同学", "肖爱同学", "晓爱同学", "小爱童鞋", "小爱同鞋", "校爱同学", "小爱通学", "有爱同学", "小爱同雪", "小哎同学", "小安同学", "晓安同学", "小矮同学", "小爱同", "小艾同", "有爱浇水"],
        "小爱": ["小艾", "肖爱", "晓爱", "校爱"],
        "你好小白": ["你好晓白", "你好小百", "你好肖白", "您好小白"],
        "贾维斯": ["甲维斯", "假维斯", "嘉维斯", "加维斯", "佳维斯", "jarvis"],
    ]

    static var mode: Mode {
        get {
            guard let raw = UserDefaults.standard.string(forKey: modeKey),
                  let parsed = Mode(rawValue: raw) else { return .wakeStrict }
            return parsed
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: modeKey)
        }
    }

    static var wakeWord: String {
        get { sanitize(UserDefaults.standard.string(forKey: wakeWordKey) ?? defaultWakeWord) }
        set { UserDefaults.standard.set(sanitize(newValue), forKey: wakeWordKey) }
    }

    static var chimeEnabled: Bool {
        get { UserDefaults.standard.object(forKey: chimeKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: chimeKey) }
    }

    static var speechPause: SpeechPause {
        get {
            guard let raw = UserDefaults.standard.string(forKey: speechPauseKey),
                  let parsed = SpeechPause(rawValue: raw) else { return .relaxed }
            return parsed
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: speechPauseKey)
        }
    }

    /// 清洗自定义唤醒词：去首尾空白与标点，至少 2 个有效字，最多 12 个字；不合法时回退「小白」。
    static func sanitize(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { $0.isLetter || $0.isNumber }
        guard cleaned.count >= 2 else { return defaultWakeWord }
        return String(cleaned.prefix(12))
    }

    /// 当前唤醒词允许用于「去吧 + 助手称呼」收尾锁单的精确称呼集合（按字数从长到短排列，绝不机械截断自定义词）。
    static func commitTargetNames(for customWakeWord: String? = nil) -> [String] {
        let active = sanitize(customWakeWord ?? wakeWord)
        var raw = [active]
        switch active {
        case "小爱同学":
            raw.append("小爱")
        case "小白":
            raw.append(contentsOf: ["小白助手", "小白同学"])
        case "小白助手":
            raw.append(contentsOf: ["小白", "小白同学"])
        case "你好小白":
            raw.append(contentsOf: ["小白", "小白助手", "小白同学"])
        default:
            if !active.allSatisfy(\.isASCII), !active.hasSuffix("同学"), !active.hasSuffix("助手") {
                raw.append("\(active)同学")
            }
        }
        var seen = Set<String>()
        return raw
            .filter { seen.insert($0).inserted }
            .sorted { $0.count > $1.count }
    }

    /// 供设置页与使用说明动态展示的最顺口收尾示例（如「去吧小爱」或「去吧小白」）。
    static func commitTailDisplayExample(for customWakeWord: String? = nil) -> String {
        let active = sanitize(customWakeWord ?? wakeWord)
        switch active {
        case "小爱同学": return "去吧小爱"
        case "小白助手", "你好小白": return "去吧小白"
        default: return "去吧\(active)"
        }
    }

    /// 组装发给火山豆包 ASR 2.0 `corpus.context.hotwords` 的高优热词列表。
    static func hotwords(for customWakeWord: String? = nil) -> [String] {
        let active = sanitize(customWakeWord ?? wakeWord)
        var list = [active]
        if active == "小白" {
            list.append("小白助手")
        }
        list.append(contentsOf: ["\(active)停", "\(active)暂停", "停下", "暂停", "取消"])
        for target in commitTargetNames(for: active) {
            list.append("去吧\(target)")
        }
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }
}

/// 唤醒词识别与指令解析（单字拼音全缓存 + 预编译模板，主线程单次匹配 < 0.05ms，绝不阻塞 UI/音频）。
enum WakeWordMatcher {
    struct Match: Equatable, Sendable {
        let matched: Bool
        let remainder: String
    }

    struct CommitTailMatch: Equatable, Sendable {
        let matched: Bool
        /// 剥离句尾「去吧+<助手称呼>」后的前序原文（保留前序唤醒词供后续门禁统一鉴权）。
        let bodyBeforeTail: String
    }

    private struct CompiledCandidate {
        let raw: String
        let lower: String
        let isASCII: Bool
        let chars: [Character]
        let lowerChars: [String]
        let strictKeys: [String]
        let relaxedKeys: [String]
        let allowFuzzySlip: Bool
    }

    private struct CompiledWakeSet {
        let wakeWord: String
        let primary: CompiledCandidate
        let aliases: [CompiledCandidate]
    }

    private static let cacheLock = NSLock()
    private static var strictCharCache = [Character: String]()
    private static var relaxedCharCache = [Character: String]()
    private static var wakeSetCache = [String: CompiledWakeSet]()

    private static let leadingFillers: [String] = [
        "哈喽", "你好", "那个", "请问", "麻烦", "嘿", "嗨", "喂", "哎", "诶", "哦", "嗯",
        "hey", "hi", "hello", "ok", "okay",
    ]

    private static let wakeOnlyFillers: Set<String> = [
        "在吗", "在不在", "在不在呀", "在不在啊", "在呢吗", "你好", "哈喽", "听得到吗", "能听到吗", "在么",
    ]

    private static let stopWords: Set<String> = [
        "停", "停下", "停止", "停一停", "停下来", "停了吧", "停吧", "别动", "别点了", "别点",
        "别操作", "别操作了", "别干了", "取消", "算了", "不用了", "停止操作", "住手", "先停下",
        "先停", "停停", "停止停止", "stop", "cancel",
    ]

    private static let pauseWords: Set<String> = [
        "暂停", "暂停一下", "先暂停", "暂停吧", "歇会儿", "先停一下", "pause",
    ]

    private static let trivialFillers: Set<String> = [
        "嗯", "啊", "哦", "噢", "额", "呃", "唉", "哎", "哈", "喂", "哼", "呵", "嗯嗯", "啊啊", "哦哦",
    ]

    /// 将单个字符转换为无声调小写拼音/拉丁键（全局内存缓存，每个汉字全生命周期只调用一次 CFStringTransform）。
    static func phoneticKey(of scalarText: String) -> String {
        let trimmed = scalarText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.count == 1, let ch = trimmed.first {
            return cachedStrictKey(for: ch)
        }
        return trimmed.map { cachedStrictKey(for: $0) }.joined()
    }

    /// 归一化常见方言/口音混音（平翘舌 zh/ch/sh -> z/c/s，前后鼻音 ng -> n）。
    static func relaxedPhoneticKey(of scalarText: String) -> String {
        let trimmed = scalarText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.count == 1, let ch = trimmed.first {
            return cachedRelaxedKey(for: ch)
        }
        return trimmed.map { cachedRelaxedKey(for: $0) }.joined()
    }

    private static func cachedStrictKey(for ch: Character) -> String {
        if ch.isASCII {
            return (ch.isLetter || ch.isNumber) ? String(ch).lowercased() : ""
        }
        cacheLock.lock()
        if let hit = strictCharCache[ch] {
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()

        let mutable = NSMutableString(string: String(ch))
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let key = (mutable as String)
            .lowercased()
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber) }

        cacheLock.lock()
        if strictCharCache.count > 4096 { strictCharCache.removeAll(keepingCapacity: true) }
        strictCharCache[ch] = key
        cacheLock.unlock()
        return key
    }

    private static func cachedRelaxedKey(for ch: Character) -> String {
        if ch.isASCII {
            return (ch.isLetter || ch.isNumber) ? String(ch).lowercased() : ""
        }
        cacheLock.lock()
        if let hit = relaxedCharCache[ch] {
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()

        var key = cachedStrictKey(for: ch)
        if key.hasPrefix("zh") { key = "z" + key.dropFirst(2) }
        else if key.hasPrefix("ch") { key = "c" + key.dropFirst(2) }
        else if key.hasPrefix("sh") { key = "s" + key.dropFirst(2) }
        if key.hasSuffix("ng") { key = String(key.dropLast()) }

        cacheLock.lock()
        if relaxedCharCache.count > 4096 { relaxedCharCache.removeAll(keepingCapacity: true) }
        relaxedCharCache[ch] = key
        cacheLock.unlock()
        return key
    }

    private static func compiledWakeSet(for wakeWord: String) -> CompiledWakeSet {
        let wake = VoiceTriggerChoice.sanitize(wakeWord)
        cacheLock.lock()
        if let cached = wakeSetCache[wake] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        func compile(_ text: String, allowFuzzySlip: Bool) -> CompiledCandidate {
            let chars = Array(text)
            let isASCII = text.allSatisfy(\.isASCII)
            let lowerChars = chars.map { String($0).lowercased() }
            let strictKeys = isASCII ? [] : chars.map { cachedStrictKey(for: $0) }
            let relaxedKeys = isASCII ? [] : chars.map { cachedRelaxedKey(for: $0) }
            return CompiledCandidate(
                raw: text,
                lower: text.lowercased(),
                isASCII: isASCII,
                chars: chars,
                lowerChars: lowerChars,
                strictKeys: strictKeys,
                relaxedKeys: relaxedKeys,
                allowFuzzySlip: allowFuzzySlip
            )
        }

        let primary = compile(wake, allowFuzzySlip: wake.count >= 4)
        let aliases = (VoiceTriggerChoice.presetCorrections[wake] ?? [])
            .sorted { $0.count > $1.count }
            .map { compile($0, allowFuzzySlip: false) }
        let set = CompiledWakeSet(wakeWord: wake, primary: primary, aliases: aliases)

        cacheLock.lock()
        if wakeSetCache.count > 32 { wakeSetCache.removeAll(keepingCapacity: true) }
        wakeSetCache[wake] = set
        cacheLock.unlock()
        return set
    }

    /// 预计算整句字符与拼音数组（每个位置 O(1) 复用，不再嵌套重复转换）。
    private struct PreparedUtterance {
        let chars: [Character]
        let lowerChars: [String]
        let isValid: [Bool]
        let strictKeys: [String]
        let relaxedKeys: [String]

        init(_ text: String) {
            let chars = Array(text)
            self.chars = chars
            self.lowerChars = chars.map { String($0).lowercased() }
            self.isValid = chars.map { $0.isLetter || $0.isNumber }
            self.strictKeys = chars.map { ($0.isLetter || $0.isNumber) ? WakeWordMatcher.cachedStrictKey(for: $0) : "" }
            self.relaxedKeys = chars.map { ($0.isLetter || $0.isNumber) ? WakeWordMatcher.cachedRelaxedKey(for: $0) : "" }
        }
    }

    /// 尝试从句子开头匹配唤醒词（允许前导“嘿/嗨/你好”与标点），返回是否命中及剥离唤醒词后的净指令。
    static func matchPrefix(_ utterance: String, wakeWord: String) -> Match {
        let set = compiledWakeSet(for: wakeWord)
        let body = stripLeadingFiller(utterance)
        guard !body.isEmpty else { return Match(matched: false, remainder: "") }
        let prepared = PreparedUtterance(body)
        if let endIdx = matchCandidate(set.primary, in: prepared, at: 0) {
            let after = String(prepared.chars[endIdx...])
            return Match(matched: true, remainder: cleanRemainder(after, wakeWord: set.wakeWord))
        }
        for alias in set.aliases {
            if let endIdx = matchCandidate(alias, in: prepared, at: 0) {
                let after = String(prepared.chars[endIdx...])
                return Match(matched: true, remainder: cleanRemainder(after, wakeWord: set.wakeWord))
            }
        }
        return Match(matched: false, remainder: body)
    }

    /// 在整句话任意位置扫描唤醒词（取最后一次出现）：
    /// 无条件丢弃唤醒词之前的所有杂音，只留后面的指令。全缓存 O(N) 扫描，耗时 < 0.05ms。
    static func matchAnywhere(_ utterance: String, wakeWord: String) -> Match {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Match(matched: false, remainder: "") }
        let set = compiledWakeSet(for: wakeWord)
        let prepared = PreparedUtterance(trimmed)
        let count = prepared.chars.count
        var lastEndIndex: Int? = nil

        for offset in 0..<count {
            guard prepared.isValid[offset] else { continue }
            if let endIdx = matchCandidate(set.primary, in: prepared, at: offset) {
                lastEndIndex = endIdx
                continue
            }
            // 内置别名表快速字面/同音匹配
            for alias in set.aliases {
                if let endIdx = matchAliasFast(alias, in: prepared, at: offset) {
                    lastEndIndex = endIdx
                    break
                }
            }
        }

        if let endIdx = lastEndIndex {
            let after = String(prepared.chars[endIdx...])
            return Match(matched: true, remainder: cleanRemainder(after, wakeWord: set.wakeWord))
        }
        return Match(matched: false, remainder: trimmed)
    }

    /// 检测句子中是否包含「唤醒词 + 停止/暂停词」（支持句首、句中及句尾短句）。
    static func matchStopWithWakeWord(_ utterance: String, wakeWord: String) -> (matched: Bool, pause: Bool) {
        let hit = matchAnywhere(utterance, wakeWord: wakeWord)
        guard hit.matched else { return (false, false) }
        if let kind = classifyStop(hit.remainder) {
            return (true, kind == .pause)
        }
        return (false, false)
    }

    /// 识别并剥离句尾唯一主动收尾口令「去吧 + 助手称呼」（仅匹配句末，后面紧跟任何字母或汉字均不触发，防止误伤正文）。
    static func stripExplicitCommitTail(_ utterance: String, wakeWord: String) -> CommitTailMatch {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return CommitTailMatch(matched: false, bodyBeforeTail: "") }
        let prepared = PreparedUtterance(trimmed)
        let ranges = findCommitTailRanges(in: prepared, wakeWord: wakeWord)
        guard let last = ranges.last else {
            return CommitTailMatch(matched: false, bodyBeforeTail: trimmed)
        }
        // 句末收尾词之后不得再有任何有效汉字、字母或数字（只允许句号/问号/叹号等尾标点与空白）。
        if (last.endCharIndex..<prepared.chars.count).contains(where: { prepared.isValid[$0] }) {
            return CommitTailMatch(matched: false, bodyBeforeTail: trimmed)
        }
        let body = trimTrailingPunctuation(String(prepared.chars[..<last.startCharIndex]))
        return CommitTailMatch(matched: true, bodyBeforeTail: body)
    }

    /// 在同一未断句流式语音槽内定位第 `occurrence`（从 1 开始）个「去吧 + 助手称呼」锚点，并返回其后的新增文本；若云端改写导致锚点丢失则返回 `nil`。
    static func sliceAfterCommitTail(_ utterance: String, wakeWord: String, occurrence: Int = 1) -> String? {
        guard occurrence >= 1 else { return utterance }
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let prepared = PreparedUtterance(trimmed)
        let ranges = findCommitTailRanges(in: prepared, wakeWord: wakeWord)
        guard ranges.count >= occurrence else { return nil }
        let anchorEnd = ranges[occurrence - 1].endCharIndex
        let rawSuffix = String(prepared.chars[anchorEnd...])
        return trimLeadingPunctuation(rawSuffix).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    enum StopKind: Equatable, Sendable { case stop, pause }

    static func classifyStop(_ raw: String) -> StopKind? {
        let normalized = normalizeShortCommand(raw)
        guard !normalized.isEmpty else { return nil }
        if pauseWords.contains(normalized) { return .pause }
        if stopWords.contains(normalized) { return .stop }
        return nil
    }

    static func isWakeOnlyRemainder(_ remainder: String) -> Bool {
        let normalized = normalizeShortCommand(remainder)
        return normalized.isEmpty || wakeOnlyFillers.contains(normalized)
    }

    static func isTrivialNoise(_ text: String) -> Bool {
        let letters = text.filter { $0.isLetter || $0.isNumber }
        if letters.isEmpty { return true }
        let lower = letters.lowercased()
        if trivialFillers.contains(lower) { return true }
        return false
    }

    static func validCharCount(_ text: String) -> Int {
        text.filter { $0.isLetter || $0.isNumber }.count
    }

    // MARK: - Private

    private static func stripLeadingFiller(_ text: String) -> String {
        var current = trimLeadingPunctuation(text)
        let lower = current.lowercased()
        for filler in leadingFillers {
            if lower.hasPrefix(filler) {
                let nextIndex = current.index(current.startIndex, offsetBy: filler.count)
                if filler.allSatisfy(\.isASCII), nextIndex < current.endIndex, current[nextIndex].isLetter {
                    continue
                }
                let rest = trimLeadingPunctuation(String(current[nextIndex...]))
                if !rest.isEmpty {
                    current = rest
                    break
                }
            }
        }
        return current
    }

    /// 别名快速字面匹配（避免对 16 个别名重复做模糊拼音比对，极速且零误判）。
    private static func matchAliasFast(_ alias: CompiledCandidate, in u: PreparedUtterance, at start: Int) -> Int? {
        if alias.isASCII {
            return matchASCIICandidate(alias, in: u, at: start)
        }
        var ti = start
        var matched = 0
        let targetCount = alias.chars.count
        let total = u.chars.count
        while ti < total && matched < targetCount {
            if !u.isValid[ti] {
                if matched > 0 { ti += 1; continue }
                return nil
            }
            if u.lowerChars[ti] != alias.lowerChars[matched] { return nil }
            matched += 1
            ti += 1
        }
        return matched == targetCount ? ti : nil
    }

    private static func matchASCIICandidate(_ c: CompiledCandidate, in u: PreparedUtterance, at start: Int) -> Int? {
        let len = c.chars.count
        guard start + len <= u.chars.count else { return nil }
        if start > 0 && u.chars[start - 1].isASCII && u.chars[start - 1].isLetter { return nil }
        for i in 0..<len {
            if u.lowerChars[start + i] != c.lowerChars[i] { return nil }
        }
        let end = start + len
        if end < u.chars.count && u.chars[end].isASCII && u.chars[end].isLetter { return nil }
        return end
    }

    private static func matchCandidate(_ c: CompiledCandidate, in u: PreparedUtterance, at start: Int) -> Int? {
        if c.isASCII {
            return matchASCIICandidate(c, in: u, at: start)
        }
        var ti = start
        var matched = 0
        var slips = 0
        let targetCount = c.chars.count
        let total = u.chars.count

        while ti < total && matched < targetCount {
            if !u.isValid[ti] {
                if matched > 0 { ti += 1; continue }
                return nil
            }
            let exact = u.lowerChars[ti] == c.lowerChars[matched]
            let samePinyin = !c.strictKeys[matched].isEmpty && u.strictKeys[ti] == c.strictKeys[matched]
            let sameRelaxed = targetCount >= 3 && !c.relaxedKeys[matched].isEmpty && u.relaxedKeys[ti] == c.relaxedKeys[matched]

            if exact || samePinyin || sameRelaxed {
                matched += 1
                ti += 1
                continue
            }
            if c.allowFuzzySlip && slips == 0 {
                let actual = u.relaxedKeys[ti]
                let expected = c.relaxedKeys[matched]
                if !actual.isEmpty && !expected.isEmpty && isNearSyllable(actual, expected) {
                    slips += 1
                    matched += 1
                    ti += 1
                    continue
                }
            }
            return nil
        }
        return matched == targetCount ? ti : nil
    }

    private static func isNearSyllable(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        if a.first == b.first && a.count >= 2 && b.count >= 2 { return true }
        if a.count >= 2 && b.count >= 2 && a.suffix(2) == b.suffix(2) { return true }
        return editDistanceAtMostOne(a, b)
    }

    private static func editDistanceAtMostOne(_ a: String, _ b: String) -> Bool {
        let ca = Array(a), cb = Array(b)
        if abs(ca.count - cb.count) > 1 { return false }
        var i = 0, j = 0, diffs = 0
        while i < ca.count && j < cb.count {
            if ca[i] == cb[j] {
                i += 1; j += 1
            } else {
                diffs += 1
                if diffs > 1 { return false }
                if ca.count > cb.count { i += 1 }
                else if cb.count > ca.count { j += 1 }
                else { i += 1; j += 1 }
            }
        }
        if i < ca.count || j < cb.count { diffs += 1 }
        return diffs <= 1
    }

    private static func cleanRemainder(_ raw: String, wakeWord: String) -> String {
        var rest = trimLeadingPunctuation(raw)
        if wakeWord == "小白", rest.hasPrefix("助手") {
            rest = trimLeadingPunctuation(String(rest.dropFirst(2)))
        }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func trimLeadingPunctuation(_ text: String) -> String {
        var s = text
        while let first = s.first, !(first.isLetter || first.isNumber) {
            s.removeFirst()
        }
        return s
    }

    private static func trimTrailingPunctuation(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trailingPunct: Set<Character> = ["，", ",", "。", ".", "！", "!", "？", "?", "；", ";", "：", ":", "、", "…", "~", "～"]
        while let last = s.last, last.isWhitespace || trailingPunct.contains(last) {
            s.removeLast()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 扫描文本内所有「去吧 + 助手称呼」片段的起止字符下标（兼容豆包标点在“去吧”与名字之间插入单个逗号或空格）。
    private static func findCommitTailRanges(
        in u: PreparedUtterance,
        wakeWord: String
    ) -> [(startCharIndex: Int, endCharIndex: Int)] {
        let count = u.chars.count
        guard count >= 4 else { return [] }
        let targetSets = VoiceTriggerChoice.commitTargetNames(for: wakeWord).map { compiledWakeSet(for: $0) }
        let allowedMidSeparators: Set<Character> = [" ", "\t", "，", ",", "、"]
        var results = [(startCharIndex: Int, endCharIndex: Int)]()
        var i = 0
        while i + 1 < count {
            guard u.chars[i] == "去" && u.chars[i + 1] == "吧" else {
                i += 1
                continue
            }
            var nameStart = i + 2
            var skipped = 0
            while nameStart < count && !u.isValid[nameStart] && skipped < 2 && allowedMidSeparators.contains(u.chars[nameStart]) {
                nameStart += 1
                skipped += 1
            }
            guard nameStart < count && u.isValid[nameStart] else {
                i += 1
                continue
            }
            var matchedEnd: Int? = nil
            for set in targetSets {
                if let endIdx = matchCandidate(set.primary, in: u, at: nameStart) {
                    matchedEnd = endIdx
                    break
                }
                for alias in set.aliases {
                    if let endIdx = matchAliasFast(alias, in: u, at: nameStart) {
                        matchedEnd = endIdx
                        break
                    }
                }
                if matchedEnd != nil { break }
            }
            if let endIdx = matchedEnd {
                results.append((startCharIndex: i, endCharIndex: endIdx))
                i = max(i + 2, endIdx)
            } else {
                i += 1
            }
        }
        return results
    }

    private static func normalizeShortCommand(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { $0.isLetter || $0.isNumber }
            .lowercased()
        for suffix in ["一下", "吧", "啊", "呀", "哦", "呢", "啦", "了"] where s.count > suffix.count && s.hasSuffix(suffix) {
            s.removeLast(suffix.count)
        }
        return s
    }

    /// 判断一句已定稿的语音指令在语法上是否明显停在半截（如“帮我打开我的微信，看一下我的”“打开微信然后”“输入”）。
    static func looksIncompleteCommand(_ rawText: String) -> Bool {
        var s = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = s.last, !(last.isLetter || last.isNumber) {
            s.removeLast()
        }
        guard !s.isEmpty else { return false }
        if classifyStop(s) != nil || isWakeOnlyRemainder(s) { return false }

        // 1. 无论句子长短，停在这些词尾在中文语法上必然尚未说完（注意：不含“看一下/看看/查一下”，因为“打开XX看一下”是完整连动句！）
        let danglingSuffixes: [String] = [
            "我的", "你的", "他的", "她的", "它的",
            "的", "地", "得", "把", "被", "给", "向", "往", "在", "从",
            "和", "跟", "与", "或", "或者", "以及",
            "然后", "接着", "并且", "而且", "顺便", "还有", "再", "再帮我", "然后再",
            "帮我", "请帮我", "麻烦", "麻烦你", "麻烦帮我", "我想", "我要", "帮我把",
            "切换到", "切到", "滑到", "拖到",
            "输入", "填写", "发给", "发送给", "发消息给", "发微信说", "发消息说",
            "对他说", "跟他说", "打电话给", "拨打", "告诉", "说",
            "那个", "这个", "一下那个", "一下这个",
        ]
        for suffix in danglingSuffixes where s.hasSuffix(suffix) {
            return true
        }

        // 2. 及物动作词仅在前面还没有任何宾语/主题（如只说了“帮我打开”“帮我看一下”“搜索”）时才算未说完；
        //    另外若带有“先…”（如“先帮我打开微信”）且后半句“再/然后”尚未出现，也明确属于前半截话。
        var core = s
        for prefix in ["请帮我", "麻烦帮我", "麻烦你", "帮我", "麻烦", "请", "现在"] where core.hasPrefix(prefix) {
            core = String(core.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if (s.hasPrefix("先") || core.hasPrefix("先")),
           !s.contains("再"), !s.contains("然后"), !s.contains("接着") {
            return true
        }
        let bareVerbs: Set<String> = [
            "打开", "启动", "进入", "去打开", "去看看",
            "看一下", "看看", "查一下", "查查", "找一下", "找找", "搜一下", "搜索", "查找",
            "点击", "点一下", "长按", "清理", "删除", "删掉", "发送", "问一下", "问问",
        ]
        if bareVerbs.contains(core) {
            return true
        }
        return false
    }

    /// 将因说话停顿被云端切成两段的语音自然拼接为一整句（自动消掉半截话末尾被 ASR 误补的句号）。
    static func joinUtteranceSegments(_ first: String, _ second: String) -> String {
        let a = first.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = second.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return b }
        guard !b.isEmpty else { return a }

        let aIncomplete = looksIncompleteCommand(a)
        var head = a
        let terminalPunct: Set<Character> = ["。", "！", "？", ".", "!", "?", "，", ",", "、", "；", ";", "…"]
        while let last = head.last, terminalPunct.contains(last) {
            head.removeLast()
        }
        guard !head.isEmpty else { return b }

        if aIncomplete {
            if let lastChar = head.last, let firstChar = b.first,
               lastChar.isASCII && (lastChar.isLetter || lastChar.isNumber),
               firstChar.isASCII && (firstChar.isLetter || firstChar.isNumber) {
                return "\(head) \(b)"
            }
            return head + b
        } else {
            return "\(head)，\(b)"
        }
    }
}

/// 实时语音指令状态机：统一管理待命、唤醒、干活中叫名即停、温和插话与 12 秒连续追问窗口。
struct WakeWordGate: Sendable {
    enum Decision: Equatable, Sendable {
        case ignore
        case wakeOnly
        case stopTask(pause: Bool)
        case startCommand(String)
        case steerCommand(String)
    }

    private(set) var followUpUntil: Double = 0

    func isFollowUpOpen(at now: Double) -> Bool {
        now < followUpUntil
    }

    mutating func openFollowUp(at now: Double, duration: Double = VoiceTriggerChoice.followUpSeconds) {
        followUpUntil = max(followUpUntil, now + max(1, duration))
    }

    /// 用户在追问窗开启期间正在持续说话时自动续期，彻底防止“刚开口窗开着、说完定稿窗过期导致卡在识别中”。
    mutating func extendFollowUpWhileSpeaking(at now: Double, extra: Double = 6.0) {
        guard isFollowUpOpen(at: now) else { return }
        followUpUntil = max(followUpUntil, now + max(2, extra))
    }

    mutating func closeFollowUp() {
        followUpUntil = 0
    }

    /// 对一句已定稿（final）的语音文本做路由决策（支持传入已算好的 hit，避免重复扫描）。
    mutating func routeFinal(
        _ rawText: String,
        mode: VoiceTriggerChoice.Mode,
        wakeWord: String,
        isWorking: Bool,
        now: Double,
        precomputedHit: WakeWordMatcher.Match? = nil
    ) -> Decision {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .ignore }

        switch mode {
        case .wakeFollowUp, .wakeStrict:
            let hit = precomputedHit ?? WakeWordMatcher.matchAnywhere(text, wakeWord: wakeWord)
            if hit.matched {
                if let stopKind = WakeWordMatcher.classifyStop(hit.remainder) {
                    closeFollowUp()
                    return .stopTask(pause: stopKind == .pause)
                }
                if WakeWordMatcher.isWakeOnlyRemainder(hit.remainder) {
                    openFollowUp(at: now, duration: VoiceTriggerChoice.wakePromptSeconds)
                    return .wakeOnly
                }
                // 收到明确指令准备执行，立刻落锁关闭倾听窗，避免后续闲聊误触发。
                closeFollowUp()
                if isWorking {
                    return .steerCommand(hit.remainder)
                }
                return .startCommand(hit.remainder)
            }

            // 未出现唤醒词：干活中一律忽略（零误打断）
            if isWorking { return .ignore }

            // 空闲且处于倾听窗内：收到 1 条有效指令即立刻落锁，不再继续监听无唤醒词语音。
            if isFollowUpOpen(at: now) {
                if let stopKind = WakeWordMatcher.classifyStop(text) {
                    closeFollowUp()
                    return .stopTask(pause: stopKind == .pause)
                }
                guard !WakeWordMatcher.isTrivialNoise(text) else { return .ignore }
                closeFollowUp()
                return .startCommand(text)
            }

            return .ignore

        case .freeTalk:
            let hit = precomputedHit ?? WakeWordMatcher.matchAnywhere(text, wakeWord: wakeWord)
            if hit.matched {
                if let stopKind = WakeWordMatcher.classifyStop(hit.remainder) {
                    return .stopTask(pause: stopKind == .pause)
                }
                if WakeWordMatcher.isWakeOnlyRemainder(hit.remainder) {
                    openFollowUp(at: now, duration: VoiceTriggerChoice.wakePromptSeconds)
                    return .wakeOnly
                }
                if isWorking {
                    guard WakeWordMatcher.validCharCount(hit.remainder) >= 2 else { return .ignore }
                    return .steerCommand(hit.remainder)
                }
                return .startCommand(hit.remainder)
            }
            if isWorking, let stopKind = WakeWordMatcher.classifyStop(text) {
                return .stopTask(pause: stopKind == .pause)
            }
            guard !WakeWordMatcher.isTrivialNoise(text) else { return .ignore }
            if isWorking {
                guard WakeWordMatcher.validCharCount(text) >= 2 else { return .ignore }
                return .steerCommand(text)
            }
            return .startCommand(text)
        }
    }

    /// 决定一段流式未定稿（partial）语音是否应该打断正在外放的 AI 播报，防止 1 个杂音字误掐播报。
    func shouldInterruptSpeech(
        _ rawText: String,
        mode: VoiceTriggerChoice.Mode,
        wakeWord: String,
        isWorking: Bool,
        now: Double,
        precomputedHit: WakeWordMatcher.Match? = nil
    ) -> Bool {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        switch mode {
        case .wakeFollowUp, .wakeStrict:
            let hit = precomputedHit ?? WakeWordMatcher.matchAnywhere(text, wakeWord: wakeWord)
            if hit.matched { return true }
            if !isWorking && isFollowUpOpen(at: now) {
                return WakeWordMatcher.validCharCount(text) >= 2 && !WakeWordMatcher.isTrivialNoise(text)
            }
            return false
        case .freeTalk:
            return WakeWordMatcher.validCharCount(text) >= 2 && !WakeWordMatcher.isTrivialNoise(text)
        }
    }
}

/// `wait_for_owner` 原地挂起期间的机主语音分类器：
/// 支持免唤醒词识别明确完成短语（“好了/搞定了/输完了/继续”）与取消短语，同时严格忽略带否定词（“还没好/等一下”）及旁人无关环境闲聊。
enum OwnerTakeoverDecision: Equatable, Sendable {
    case ignore
    case cancel
    case resume(supplement: String?)
}

enum OwnerTakeoverMatcher {
    private static let cancelExact: Set<String> = [
        "取消", "算了", "算了吧", "不用了", "不弄了", "不要弄了", "不用弄了", "别弄了", "不搞了", "不要了", "不查了",
        "停", "停下", "停止", "结束", "暂停", "先不弄了", "取消任务", "停止任务",
    ]

    private static let completionPrefixes: [String] = [
        "已经弄好了", "已经搞定了", "已经输完了", "已经验证完了", "已经完成了", "已经好了",
        "弄好了", "弄完了", "搞定了", "搞完了", "输完了", "输好了", "填完了", "填好了",
        "验证完了", "验证好了", "滑完了", "滑好了", "刷完了", "通过了", "过啦", "过了",
        "完成了", "可以继续了", "可以了", "行了", "好啦", "好了", "好的",
        "继续吧", "继续做", "继续操作", "继续执行", "继续", "接着做", "接着弄", "接着来",
        "ok了", "okay", "ok",
    ]

    private static let negationMarkers: [String] = [
        "还没", "没好", "没弄", "没搞", "没输", "没收", "没来", "等一下", "等会儿", "等等", "稍等", "别继续", "不要继续",
    ]

    static func classify(_ rawText: String, wakeWord: String) -> OwnerTakeoverDecision {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .ignore }

        let hit = WakeWordMatcher.matchAnywhere(trimmed, wakeWord: wakeWord)
        if hit.matched {
            if WakeWordMatcher.classifyStop(hit.remainder) != nil {
                return .cancel
            }
            if WakeWordMatcher.isWakeOnlyRemainder(hit.remainder) {
                return .ignore
            }
            let rem = hit.remainder.trimmingCharacters(in: .whitespacesAndNewlines)
            let normRem = normalize(rem)
            if negationMarkers.contains(where: { normRem.contains($0) }) {
                return .ignore
            }
            if cancelExact.contains(normRem) {
                return .cancel
            }
            if let rest = stripCompletionPrefix(from: rem) {
                return .resume(supplement: rest)
            }
            return .resume(supplement: rem)
        }

        let norm = normalize(trimmed)
        guard !norm.isEmpty else { return .ignore }
        if negationMarkers.contains(where: { norm.contains($0) }) {
            return .ignore
        }
        if cancelExact.contains(norm) {
            return .cancel
        }
        if let rest = stripCompletionPrefix(from: trimmed) {
            return .resume(supplement: rest)
        }
        return .ignore
    }

    private static func normalize(_ text: String) -> String {
        var s = text.lowercased().filter { $0.isLetter || $0.isNumber }
        for filler in ["嗯", "啊", "哦", "呢", "吧", "啦", "嘞", "呀"] where s.count > 2 && s.hasSuffix(filler) {
            s.removeLast(filler.count)
        }
        return s
    }

    /// 若文本以明确完成短语开头，返回剥离完成词后的补充说明（无补充则返回 `.some(nil)`；未命中完成词返回 `nil`）。
    private static func stripCompletionPrefix(from raw: String) -> String?? {
        var working = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        for lead in ["嗯", "喂", "诶", "哎"] where working.count > lead.count + 1 && working.hasPrefix(lead) {
            let after = working.dropFirst(lead.count).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            if !after.isEmpty { working = after }
        }
        let lower = working.lowercased()
        for prefix in completionPrefixes {
            if lower.hasPrefix(prefix) {
                var tail = String(working.dropFirst(prefix.count))
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                for particle in ["啦", "了", "吧", "啊", "哦", "呢", "嘞", "呀"] where tail.hasPrefix(particle) {
                    tail = String(tail.dropFirst(particle.count))
                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                }
                for nextDone in ["继续吧", "继续", "接着做", "可以继续了", "可以了"] where tail.lowercased() == nextDone {
                    tail = ""
                }
                if tail.isEmpty || WakeWordMatcher.validCharCount(tail) < 2 {
                    return .some(nil)
                }
                return .some(tail)
            }
        }
        return nil
    }
}
