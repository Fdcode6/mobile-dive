import Foundation

/// An app label is only a lookup key. Only the local resolver decides which
/// installed application, if any, it identifies.
enum LaunchName {
    private static let punctuation = CharacterSet(charactersIn: " .,’'&+-–—‐‑!#()·・®™")

    static func valid(_ name: String) -> Bool {
        guard (1...240).contains(name.utf8.count), name.count <= 80,
              name.first?.isWhitespace == false, name.last?.isWhitespace == false,
              !name.hasPrefix("-"), !name.hasPrefix("."),
              !name.contains(".."), !name.contains("&&") else { return false }

        var hasWord = false
        for scalar in name.unicodeScalars {
            guard !scalar.properties.isDefaultIgnorableCodePoint else { return false }
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter,
                 .otherLetter, .decimalNumber, .letterNumber, .otherNumber:
                hasWord = true
            case .nonspacingMark, .spacingMark:
                guard hasWord else { return false }
            default:
                guard punctuation.contains(scalar) else { return false }
            }
        }
        guard hasWord else { return false }

        // Keep names like "Dr. Mario" and "Booking.com", but reject reverse
        // DNS identifiers, including an identifier followed by extra words.
        for word in name.split(separator: " ") {
            if word.hasPrefix("-"), word != "-" { return false }
            guard word.contains(".") else { continue }
            let parts = word.split(separator: ".")
            if parts.count > 2 { return false }
            if parts.count == 2, let first = parts.first,
               ["com", "org", "net", "edu", "gov", "io", "dev", "app", "local"].contains(first.lowercased()) {
                return false
            }
        }
        return true
    }

    /// A malformed control token must never fall through to keyboard input.
    static func reserved(_ text: String) -> Bool {
        let normalized = text.precomposedStringWithCompatibilityMapping.lowercased()
            .unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint && !$0.properties.isWhitespace }
        let value = String(normalized)
        return value.contains("[[skydive") || value.contains("[skydive:")
    }
}
