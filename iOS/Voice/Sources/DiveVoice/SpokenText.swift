import Foundation

/// Writes out what the voice can't read: numbers, prices, times and signs.
public enum SpokenText {
    public static func english(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "’", with: "'")
        func swap(_ pattern: String, _ make: ([String]) -> String) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
            for match in regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
                let groups = (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
                if let range = Range(match.range, in: s) { s.replaceSubrange(range, with: make(groups)) }
            }
        }
        swap(#"https?://(?:www\.)?([^\s/]+)\S*"#) { $0[1].replacingOccurrences(of: ".", with: " dot ") }
        swap(#"[*_`#“”"]+"#) { _ in "" }
        for (short, long) in [("Dr", "Doctor"), ("Mr", "Mister"), ("Mrs", "Missus"), ("Ms", "Miz"), ("vs", "versus")] {
            swap(#"\b"# + short + #"\."#) { _ in long }
        }
        swap(#"\be\.g\."#) { _ in "for example" }
        swap(#"\bi\.e\."#) { _ in "that is" }
        swap(#"\betc\."#) { _ in "et cetera." }
        // Prices and times
        swap(#"([$€£])(\d+(?:,\d{3})*(?:\.\d+)?)\s?(thousand|million|billion|[kmb])\b"#) { g in
            let scale = ["k": "thousand", "m": "million", "b": "billion"][g[3].lowercased()] ?? g[3]
            return g[2] + " " + scale + (g[1] == "$" ? " dollars" : g[1] == "€" ? " euros" : " pounds")
        }
        swap(#"([$€£])(\d+(?:,\d{3})*)(?:\.(\d{2}))?(?!\d)"#) { g in
            let unit = ["$": ("dollar", "cent"), "€": ("euro", "cent"), "£": ("pound", "penny")][g[1]] ?? ("", "")
            let whole = value(g[2]), cents = Int(g[3]) ?? 0
            let name = whole == 1 ? unit.0 : unit.0 + "s"
            let small = cents == 0 ? "" : " and " + count(cents) + " " + (cents == 1 ? unit.1 : unit.1 == "penny" ? "pence" : "cents")
            return whole == 0 && cents > 0 ? String(small.dropFirst(5)) : count(whole) + " " + name + small
        }
        swap(#"(?<=\d)\s*([ap])\.?m\b\.?(?!\w)"#) { $0[1].lowercased() == "a" ? " A M" : " P M" }
        swap(#"\b(\d{1,2}):(\d{2})(?!\d)"#) { g in
            let minutes = Int(g[2]) ?? 0
            return count(Int(g[1]) ?? 0) + (minutes == 0 ? " o'clock" : minutes < 10 ? " oh " + count(minutes) : " " + count(minutes))
        }
        swap(#" o'clock(?= [AP] M)"#) { _ in "" }
        // A long run of digits is a phone number or a code
        swap(#"(?<![\d.,])\+?\d(?:[\s().-]?\d){6,}(?![\d,])"#) { g in
            g[0].contains(",") ? g[0] : g[0].compactMap(\.wholeNumberValue).map(count).joined(separator: " ")
        }
        swap(#"\b(\d+)(?:st|nd|rd|th)\b"#) { order(Int($0[1]) ?? 0) }
        // Signs
        swap(#"(?<=\d)\s*%"#) { _ in " percent" }
        swap(#"\s*°\s*([CF])\b"#) { $0[1].uppercased() == "C" ? " degrees Celsius" : " degrees Fahrenheit" }
        for (sign, word) in [("×", "times"), ("÷", "divided by"), ("=", "equals"), ("+", "plus"), ("&", "and"), ("@", "at"), ("°", "degrees"), ("→", "to")] {
            s = s.replacingOccurrences(of: sign, with: " " + word + " ")
        }
        swap(#"(?<=\d)\s+[-−–]\s+(?=\d)"#) { _ in " minus " }
        swap(#"(?<=\d)[-–](?=\d)"#) { _ in " to " }
        swap(#"(?<=\d)/(?=\d)"#) { _ in " over " }
        // Years, then every other number
        swap(#"(?<![\d.,])(1[89]\d\d|20[1-9]\d)(?!\d|[.,]\d)"#) { g in
            let year = Int(g[1]) ?? 0, end = year % 100
            return count(year / 100) + " " + (end == 0 ? "hundred" : end < 10 ? "oh " + count(end) : count(end))
        }
        swap(#"(?<=[A-Za-z])-?(?=\d)|(?<=\d)(?=[A-Za-z])"#) { _ in " " }
        swap(#"(?<![\w.])[-−](?=\d)"#) { _ in "minus " }
        swap(#"\d[\d,]*(?:\.\d+)?"#) { g in
            let parts = g[0].split(separator: ".", maxSplits: 1)
            let whole = count(value(String(parts[0])))
            guard parts.count == 2, let digits = parts.last else { return whole + (g[0].hasSuffix(",") ? "," : "") }
            return whole + " point " + digits.compactMap(\.wholeNumberValue).map(count).joined(separator: " ")
        }
        swap(#"\s+([.,!?;:])"#) { $0[1] }
        swap(#"[ \t]{2,}"#) { _ in " " }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func value(_ digits: String) -> Int { Int(digits.filter(\.isNumber)) ?? 0 }
    private static func count(_ n: Int) -> String { spell(n, .spellOut) }
    private static func order(_ n: Int) -> String {
        // The formatter has no ordinal words, so change the last one.
        let odd = ["one": "first", "two": "second", "three": "third", "five": "fifth", "eight": "eighth", "nine": "ninth", "twelve": "twelfth"]
        let words = count(n), cut = words.lastIndex { $0 == " " || $0 == "-" }.map { words.index(after: $0) } ?? words.startIndex
        let last = String(words[cut...])
        return words[..<cut] + (odd[last] ?? (last.hasSuffix("y") ? last.dropLast() + "ieth" : last + "th"))
    }
    private static func spell(_ n: Int, _ style: NumberFormatter.Style) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = style
        return formatter.string(from: NSNumber(value: n)) ?? String(n)
    }
}
