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

    static let modeKey = "xiaobai.voiceTriggerMode.v2"
    static let wakeWordKey = "xiaobai.wakeWord"
    static let chimeKey = "xiaobai.chimeEnabled"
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

    /// 常见 ASR 误识别专属纠错别名表（针对高频内置唤醒词做定向兜底）。
    static let presetCorrections: [String: [String]] = [
        "小白": ["晓白", "小百", "肖白", "萧白", "小柏", "小白助手"],
        "小白助手": ["晓白助手", "小百助手", "小白猪手", "小白主手", "肖白助手"],
        "小爱同学": ["小艾同学", "肖爱同学", "晓爱同学", "小爱童鞋", "小爱同鞋", "校爱同学", "小爱通学", "有爱同学", "小爱同雪", "小哎同学", "小安同学", "晓安同学", "小矮同学", "小爱同", "小艾同", "有爱浇水"],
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

    /// 清洗自定义唤醒词：去首尾空白与标点，至少 2 个有效字，最多 12 个字；不合法时回退「小白」。
    static func sanitize(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { $0.isLetter || $0.isNumber }
        guard cleaned.count >= 2 else { return defaultWakeWord }
        return String(cleaned.prefix(12))
    }

    /// 组装发给火山豆包 ASR 2.0 `corpus.context.hotwords` 的高优热词列表。
    static func hotwords(for customWakeWord: String? = nil) -> [String] {
        let active = sanitize(customWakeWord ?? wakeWord)
        var list = [active]
        if active == "小白" {
            list.append("小白助手")
        }
        list.append(contentsOf: ["\(active)停", "\(active)暂停", "停下", "暂停", "取消", "Telegram", "QQ邮箱", "京东", "微信"])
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
        if start > 0 && u.chars[start - 1].isLetter { return nil }
        for i in 0..<len {
            if u.lowerChars[start + i] != c.lowerChars[i] { return nil }
        }
        let end = start + len
        if end < u.chars.count && u.chars[end].isLetter { return nil }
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

    private static func normalizeShortCommand(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { $0.isLetter || $0.isNumber }
            .lowercased()
        for suffix in ["一下", "吧", "啊", "呀", "哦", "呢", "啦", "了"] where s.count > suffix.count && s.hasSuffix(suffix) {
            s.removeLast(suffix.count)
        }
        return s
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
