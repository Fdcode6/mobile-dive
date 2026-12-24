import Foundation

/// Exact resolution belongs to InstalledAppIndex. Phonetic matches are text hints only.
enum AppNameMatcher {

    /// 系统面板或硬件开关词：说“打开通知栏/控制中心/蓝牙/飞行模式”时属于系统开关而非打开桌面 App，绝不注入应用候选。
    private static let systemPanelNouns: [String] = [
        "通知栏", "通知中心", "控制中心", "手电筒", "飞行模式", "蓝牙", "无线局域网", "个人热点",
        "勿扰模式", "专注模式", "静音", "定位", "屏幕旋转", "深色模式", "低电量模式",
    ]

    private static let launchVerbs: [String] = [
        "打开", "启动", "切换到", "切到", "进入", "点开", "去看看", "去看一下",
    ]

    private static let leadingStopFillers: [String] = [
        "我的", "一下", "这个", "那个", "手机上的", "手机里的", "里面的",
    ]

    static func asrHotwords(wakeWord: String = VoiceTriggerChoice.wakeWord, installedApps: [String] = [], userMemory: String = "") -> [String] {
        InstalledAppIndex(installedApps).hotwords(wakeWord: wakeWord, memory: userMemory)
    }

    static func contextualHint(forCommand command: String, installedApps: [String]) -> String? {
        contextualHint(forCommand: command, index: InstalledAppIndex(installedApps))
    }

    static func contextualHint(forCommand command: String, index: InstalledAppIndex) -> String? {
        guard !index.labels.isEmpty, hasAppLaunchIntent(command) else { return nil }
        let start = launchVerbs.compactMap { command.range(of: $0)?.upperBound }.min() ?? command.dropFirst().startIndex
        let tail = trimLeadingNoise(String(command[start...]))
        // Longest complete spelling first, before dropping any conversational prefix.
        for target in [tail, InstalledAppIndex.trimmed(tail)] {
            if systemPanelNouns.contains(where: { target.hasPrefix($0) }) { return nil }
            var prefix = target.prefix(96)
            while !prefix.isEmpty {
                defer { prefix = prefix.dropLast() }
                if let last = prefix.last, last.isASCII, last.isLetter,
                   let next = target[prefix.endIndex...].first, next.isASCII, next.isLetter || next.isNumber { continue }
                let spelling = String(prefix)
                switch index.lookup(spelling) {
                case .missing: continue
                case .ambiguous(let names): return clarification(names)
                case .unique(let name):
                    guard InstalledAppIndex.key(spelling) != InstalledAppIndex.key(name) else { return nil }
                    return "（本机对应的桌面名称为「\(name)」。）"
                }
            }
        }
        let matches = topMatches(forCommand: command, failedName: nil, installedApps: index.labels, limit: 5)
        guard !matches.isEmpty else { return nil }
        return "（本机近音应用仅供参考：\(matches.joined(separator: "、"))。不确定时请先向机主澄清。）"
    }

    static func clarification(_ names: [String]) -> String {
        "名称对应多个应用（\(names.joined(separator: "、"))），请先用 reply 向机主澄清，禁止自行选择。"
    }

    /// 当模型调用 `open_app` 未找到该名称时，返回带本机真实近音应用候选的纠偏反馈。
    static func openAppFailureNote(failedName: String, fullCommand: String, installedApps: [String]) -> String {
        let apps = deduplicatedApps(installedApps)
        let matches = topMatches(forCommand: fullCommand, failedName: failedName, installedApps: apps, limit: 5)
        if !matches.isEmpty {
            return "未找到名为「\(failedName)」的 App。本机近音应用仅供参考：\(matches.joined(separator: "、"))。不确定时请先向机主澄清。"
        }
        return "未找到该名称的 App，请尝试用搜索或换用桌面显示名。"
    }

    /// 判断指令是否包含打开/切换桌面 App 的意图（自动排除“打开通知栏/控制中心/蓝牙”等系统开关）。
    static func hasAppLaunchIntent(_ command: String) -> Bool {
        let compact = compactLower(command)
        guard !compact.isEmpty else { return false }
        for panel in systemPanelNouns where compact.contains(panel) {
            // 若仅是在打开系统面板（没有紧跟第二个“打开”），不算启动桌面 App
            if compact.contains("打开\(panel)") || compact.contains("下拉\(panel)") || compact.contains("开启\(panel)") {
                return false
            }
        }
        for verb in launchVerbs where compact.contains(verb) {
            return true
        }
        if compact.hasPrefix("在") && (compact.contains("里") || compact.contains("上") || compact.contains("中")) {
            return true
        }
        return false
    }


    /// 在本机已装应用列表中按跨语种声学骨架相似度检索 Top-K 候选（最低阈值过滤，不凑数）。
    static func topMatches(
        forCommand command: String,
        failedName: String?,
        installedApps: [String],
        limit: Int = 5
    ) -> [String] {
        let apps = deduplicatedApps(installedApps)
        guard !apps.isEmpty, limit > 0 else { return [] }

        var querySpans = [String]()
        if let failedName {
            let clean = failedName.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.count >= 2 { querySpans.append(clean) }
        }
        for span in candidateSpans(from: command) where !querySpans.contains(span) {
            querySpans.append(span)
        }
        guard !querySpans.isEmpty else { return [] }

        let queryPairs: [(raw: String, skel: String, pinyin: String)] = querySpans.compactMap { span in
            let sk = acousticSkeleton(span)
            guard sk.count >= 2 else { return nil }
            return (span, sk, WakeWordMatcher.phoneticKey(of: span))
        }
        guard !queryPairs.isEmpty else { return [] }

        var scored = [(app: String, score: Double)]()
        for app in apps {
            let hasLatin = app.contains { $0.isASCII && $0.isLetter }
            let appSk = acousticSkeleton(app)
            guard appSk.count >= 2 else { continue }
            var best = 0.0

            if hasLatin {
                // 含英文应用：使用跨语种辅音骨架比对（克服英文辅音丛被拆成多汉字虚元音的差异），并奖励更长音节数匹配防 2 字短前缀误撞
                var targetSkeletons = [appSk]
                if let firstWord = app.split(separator: " ").first, firstWord.count >= 4 {
                    let firstSk = acousticSkeleton(String(firstWord))
                    if firstSk.count >= 2 && firstSk != appSk {
                        targetSkeletons.append(firstSk)
                    }
                }
                for q in queryPairs {
                    for t in targetSkeletons {
                        let rawSim = skeletonSimilarity(query: q.skel, target: t)
                        let matchedLen = Double(min(q.skel.count, t.count))
                        let lengthWeight = min(1.0, 0.78 + 0.065 * matchedLen)
                        let s = rawSim * lengthWeight + 0.02
                        if s > best { best = s }
                    }
                }
            } else {
                // 纯中文应用：双方都有完整汉语声韵母（如“京东 jingdong” ≠ “吉特 jite”），使用完整无声调全拼相似度避免同声母误撞，同时保留真同音词（如“威信”=“微信”）纠偏
                let appPy = WakeWordMatcher.phoneticKey(of: app)
                guard appPy.count >= 3 else { continue }
                for q in queryPairs where abs(q.pinyin.count - appPy.count) <= 2 {
                    let s = plainEditSimilarity(q.pinyin, appPy)
                    if s > best { best = s }
                }
            }

            if best >= 0.54 {
                scored.append((app, best))
            }
        }

        scored.sort {
            if abs($0.score - $1.score) > 0.001 { return $0.score > $1.score }
            return $0.app.count < $1.app.count
        }
        return Array(scored.prefix(limit).map(\.app))
    }

    // MARK: - 跨语种声学辅音骨架（汉字取拼音声母 ↔ 英文取发音辅音骨架）

    /// 将中文、英文或中英混合词统一规约为粗粒度声学辅音骨架：
    /// - 例如 `"Telegram"` -> `"TLKLM"`，`"泰智格，让我们"` -> `"TZKLWM"`
    /// - 例如 `"Safari"` -> `"SFL"`，`"萨法里"` -> `"SFL"`
    /// - 例如 `"Chrome"` -> `"KLM"`，`"克罗姆"` -> `"KLM"`
    /// - 例如 `"TestFlight"` -> `"TSTFLT"`，`"泰斯特弗莱特"` -> `"TSTFLT"`
    static func acousticSkeleton(_ raw: String) -> String {
        var codes = [Character]()
        var asciiBuffer = ""

        func flushASCII() {
            guard !asciiBuffer.isEmpty else { return }
            codes.append(contentsOf: englishWordSkeleton(asciiBuffer))
            asciiBuffer.removeAll(keepingCapacity: true)
        }

        for ch in raw {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                // 在驼峰边界（如 Git|Hub, You|Tube, Face|Time, Air|Drop, Whats|App）自动切词，避免跨词根误触发 th/sh/ph 二合字母合并与词中 y 吞音
                if ch.isUppercase, let last = asciiBuffer.last, last.isLetter {
                    flushASCII()
                }
                asciiBuffer.append(ch.lowercased())
            } else if isCJK(ch) {
                flushASCII()
                if let c = chineseCharOnsetCode(ch) {
                    codes.append(c)
                }
            } else {
                flushASCII()
            }
        }
        flushASCII()

        // 折叠相邻重复辅音（如 App -> AP, Twitter -> TWTL）
        var collapsed = String()
        for c in codes where collapsed.last != c {
            collapsed.append(c)
        }
        return collapsed
    }

    private static func chineseCharOnsetCode(_ ch: Character) -> Character? {
        let py = WakeWordMatcher.phoneticKey(of: String(ch))
        guard !py.isEmpty else { return nil }
        if py.hasPrefix("zh") { return "Z" }
        if py.hasPrefix("ch") || py.hasPrefix("sh") { return "S" }
        guard let first = py.first else { return nil }
        switch first {
        case "b", "p": return "P"
        case "f", "v": return "F"
        case "w": return "W"
        case "d", "t": return "T"
        case "l", "r": return "L"
        case "g", "k": return "K"
        case "h": return "H"
        case "j", "q", "x": return "J"
        case "z", "c", "s": return "S"
        case "m", "n": return "M"
        case "y": return "Y"
        case "a", "e", "i", "o", "u": return "A"
        default: return nil
        }
    }

    private static func englishWordSkeleton(_ lowerWord: String) -> [Character] {
        var w = lowerWord
        for (src, dst) in [
            ("tion", "sn"),
            ("sion", "sn"),
            ("chr", "kr"),
            ("ph", "f"),
            ("ght", "t"),
            ("ck", "k"),
            ("qu", "kw"),
            ("dge", "j"),
            ("tch", "s"),
            ("ch", "s"),
            ("sh", "s"),
            ("th", "s"),
            ("wh", "w"),
        ] {
            w = w.replacingOccurrences(of: src, with: dst)
        }
        if w.hasSuffix("gh") {
            w.removeLast(2)
        }

        let chars = Array(w)
        var out = [Character]()
        for (idx, c) in chars.enumerated() {
            let next: Character? = idx + 1 < chars.count ? chars[idx + 1] : nil
            switch c {
            case "a", "e", "i", "o", "u":
                if idx == 0 { out.append("A") }
            case "b", "p": out.append("P")
            case "f", "v": out.append("F")
            case "w": out.append("W")
            case "d", "t": out.append("T")
            case "l", "r": out.append("L")
            case "g", "k", "q": out.append("K")
            case "c":
                if let next, ["e", "i", "y"].contains(next) {
                    out.append("S")
                } else {
                    out.append("K")
                }
            case "h": out.append("H")
            case "j": out.append("J")
            case "s", "z": out.append("S")
            case "m", "n": out.append("M")
            case "x":
                out.append("K")
                out.append("S")
            case "y":
                if idx == 0 { out.append("Y") }
            case "0"..."9":
                out.append(c)
            default:
                break
            }
        }
        return out
    }

    // MARK: - 相似度计算与句子候选窗口抽取

    private static func skeletonSimilarity(query qStr: String, target tStr: String) -> Double {
        let q = Array(qStr), t = Array(tStr)
        guard !q.isEmpty, !t.isEmpty else { return 0 }
        if q == t { return 1.0 }

        let m = q.count, n = t.count
        var prev = [Double](repeating: 0, count: n + 1)
        for j in 1...n {
            prev[j] = prev[j - 1] + indelCost(t[j - 1])
        }
        for i in 1...m {
            var curr = [Double](repeating: 0, count: n + 1)
            curr[0] = prev[0] + indelCost(q[i - 1])
            for j in 1...n {
                let sub = prev[j - 1] + substitutionCost(q[i - 1], t[j - 1])
                let del = prev[j] + indelCost(q[i - 1])
                let ins = curr[j - 1] + indelCost(t[j - 1])
                curr[j] = min(sub, min(del, ins))
            }
            prev = curr
        }
        let dist = prev[n]
        let norm = Double(max(m, n))
        let fullScore = max(0, 1.0 - dist / norm)

        // 若 query 是前半截音译（如仅传了 "泰智格" TZK 对比 "Telegram" TLKLM），给高吻合前缀适度保底分
        if m >= 3 && n > m && n <= m + 3 {
            let prefixTarget = String(t.prefix(m))
            let prefixScore = skeletonSimilarity(query: qStr, target: prefixTarget)
            let penalized = prefixScore * (Double(m) / Double(n) + 0.16)
            return max(fullScore, min(0.84, penalized))
        }
        return fullScore
    }

    private static func indelCost(_ c: Character) -> Double {
        // 半元音/弱滑音（如中文连读多出的“我 wo” -> W, “优” -> Y, 词首元音 A, 轻音 H）增删代价更低
        switch c {
        case "W", "Y", "A", "H": return 0.42
        default: return 0.90
        }
    }

    private static func substitutionCost(_ a: Character, _ b: Character) -> Double {
        if a == b { return 0 }
        let pair: Set<Character> = [a, b]
        // 常见中英跨语种近音混淆对：
        // Z(知/智) ↔ L(l/r) / S / J；J(吉/恰) ↔ K(g/k) / S(ch/sh)；W ↔ F(v/w)；P ↔ F
        if pair == ["Z", "L"] || pair == ["Z", "S"] || pair == ["Z", "J"] { return 0.35 }
        if pair == ["J", "K"] || pair == ["J", "S"] { return 0.30 }
        if pair == ["W", "F"] { return 0.30 }
        if pair == ["T", "K"] || pair == ["P", "F"] { return 0.55 }
        return 1.0
    }

    private static func plainEditSimilarity(_ aStr: String, _ bStr: String) -> Double {
        let a = Array(aStr), b = Array(bStr)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1.0 }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var curr = [Int](repeating: 0, count: b.count + 1)
            curr[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j - 1] + cost, min(prev[j] + 1, curr[j - 1] + 1))
            }
            prev = curr
        }
        return max(0, 1.0 - Double(prev[b.count]) / Double(max(a.count, b.count)))
    }

    /// 从完整中文指令中抽取“打开/切到/进入…”紧跟的 2~7 字滑动窗口（自动跨过“我的”等修饰词与句中逗号，以捕捉如“泰智格，让我们”被拆开的连读）。
    private static func candidateSpans(from command: String) -> [String] {
        var spans = [String]()
        let triggers = ["打开", "启动", "切换到", "切到", "进入", "点开", "在"]
        for verb in triggers {
            var searchRange = command.startIndex..<command.endIndex
            while let found = command.range(of: verb, range: searchRange) {
                searchRange = found.upperBound..<command.endIndex
                var tail = String(command[found.upperBound...])
                tail = trimLeadingNoise(tail)
                for filler in leadingStopFillers where tail.hasPrefix(filler) {
                    tail = trimLeadingNoise(String(tail.dropFirst(filler.count)))
                }
                // 过滤掉句中误插的逗号/空格，把相邻音节拼回连续字母汉字串再取前 2~7 个字符窗口
                let chars = Array(tail.filter { $0.isLetter || $0.isNumber }.prefix(8))
                guard chars.count >= 2 else { continue }
                for len in 2...min(7, chars.count) {
                    let candidate = String(chars.prefix(len))
                    if !spans.contains(candidate) {
                        spans.append(candidate)
                    }
                }
            }
        }
        return spans
    }

    private static func trimLeadingNoise(_ text: String) -> String {
        var s = text
        while let first = s.first, !(first.isLetter || first.isNumber) {
            s.removeFirst()
        }
        return s
    }

    private static func compactLower(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }


    private static func deduplicatedApps(_ apps: [String]) -> [String] {
        var seen = Set<String>()
        var out = [String]()
        for app in apps {
            let clean = app.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            if seen.insert(clean.lowercased()).inserted {
                out.append(clean)
            }
        }
        return out
    }

    static func extractLatinTokens(from text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var tokens = [String]()
        var current = ""
        for ch in text {
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "+") {
                current.append(ch)
            } else {
                if current.filter({ $0.isASCII && $0.isLetter }).count >= 2 && current.count <= 24 {
                    tokens.append(current)
                }
                current.removeAll(keepingCapacity: true)
            }
        }
        if current.filter({ $0.isASCII && $0.isLetter }).count >= 2 && current.count <= 24 {
            tokens.append(current)
        }
        return tokens
    }

    static func isCJK(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
    }
}
