import CoreGraphics
import CoreML
import Foundation
import Vision

/// Extra checks on the current, owner-shared portrait image. OCR is evidence
/// to stop, not proof that a screen is safe or that an edit field has focus.
/// Do not use recognized text as instructions. Never log it or retain it.
enum VisualGuard {
    private static let cache = FrameCache()

    static func safeToShare(_ image: CGImage) async throws -> Bool {
        try await cache.review(image).clear
    }

    static func hasVisibleKeyboard(_ image: CGImage) async throws -> Bool {
        let verdict = try await cache.review(image)
        return verdict.clear && verdict.keyboard
    }

    static func inspect(_ image: CGImage, for gesture: Gesture) async throws -> Bool {
        guard gesture.valid else { return false }
        return try await cache.review(image).allows(gesture)
    }

    struct Verdict: Sendable {
        let clear: Bool
        let keyboard: Bool
        let protected: [CGRect]

        static let unavailable = Verdict(clear: false, keyboard: false, protected: [])

        func allows(_ gesture: Gesture) -> Bool {
            guard clear, gesture.valid else { return false }
            func clearAt(_ x: Double, _ y: Double) -> Bool {
                !protected.contains { $0.contains(CGPoint(x: x, y: y)) }
            }
            switch gesture {
            case .open(let name):
                return !["passwords", "wallet", "mobile dive", "dive flight", "dive one", "dive helper",
                         "dive solo", "authenticator", "google authenticator",
                         "microsoft authenticator", "1password"].contains(name.lowercased())
            case .tap(let x, let y):
                return clearAt(x, y)
            case .drag(let x, let y, let a, let b, _):
                return clearAt(x, y) && clearAt(a, b)
            case .enter:
                return protected.isEmpty
            case .text, .erase, .home, .spotlight, .switcher:
                // Keyboard or editable-field evidence is checked by the caller.
                return true
            }
        }
    }

    /// SwiftUI, dispatch, and the frame pump may ask about the same image.
    /// Keep risk flags and locations only. A new CGImage always needs a new
    /// inspection, even if it's the same size or arrived in the same second.
    private actor FrameCache {
        private weak var examined: CGImage?
        private var last = Verdict.unavailable

        func review(_ image: CGImage) async throws -> Verdict {
            try Task.checkCancellation()
            guard image.height > image.width, image.width >= 200 else { return .unavailable }
            if examined === image { return last }
            let verdict = try await examine(image)
            try Task.checkCancellation()
            examined = image
            last = verdict
            return verdict
        }
    }

    private static func examine(_ image: CGImage) async throws -> Verdict {
        // Entirely blank and lock-transition frames cannot support input.
        guard hasContrast(image) else { return .unavailable }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        request.recognitionLanguages = [Locale.Language(identifier: "en-US")]
        request.minimumTextHeightFraction = 0.008
        // iOS can deny GPU work after the host moves into the background.
        for (stage, devices) in request.supportedComputeStageDevices {
            if let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) {
                request.setComputeDevice(cpu, for: stage)
            }
        }
        let observations = try await request.perform(on: image)
        try Task.checkCancellation()
        var policy = Policy()
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let rect = observation.boundingBox.cgRect
            let bounds = CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
            policy.observe(candidate.string, in: bounds)
        }
        return policy.verdict
    }

    static func hasContrast(_ image: CGImage) -> Bool {
        var values = [UInt8](repeating: 0, count: 40 * 80)
        return values.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 40, height: 80,
                                          bitsPerComponent: 8, bytesPerRow: 40,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: 40, height: 80))
            return Int(bytes.max() ?? 0) - Int(bytes.min() ?? 0) >= 20
        }
    }

    /// Per-inspection aggregation only. All rectangles use a top-left origin.
    struct Policy {
        private var blocked = false
        private var cancel = false
        private var confirm = false
        private var keyRows = Set<Int>()
        private var softKeys = Set<Int>()
        private var dangerous = [CGRect]()
        private var priorLine = ""

        private static let privatePrompts = [
            "enter passcode", "enter your passcode", "unlock with passcode",
            "enter pin", "enter your pin", "enter your password", "password required",
            "verification code", "one time code", "one time password", "authentication code",
            "security code", "sign in code", "recovery key", "recovery phrase",
            "enter the code", "enter your code", "scan your face", "authenticate with",
            "use face id", "use touch id", "confirm with face id", "confirm with touch id",
            "double click to pay", "double click to confirm", "confirm purchase", "confirm payment",
            "credit card number", "card security code", "share your password",
            "would like to", "wants to access", "wants to use", "access your microphone",
            "allow once", "always allow", "dont allow", "do not allow", "allow while using",
            "ask app not to track", "allow full access", "allow paste", "share entire screen",
            "trust this computer", "trust this developer", "add vpn configurations",
            "install profile", "sign in to your apple account"
        ]
        private static let actions = [
            "send", "pay", "buy", "place order", "confirm purchase", "delete", "erase", "remove account",
            "share password", "authorize", "install profile", "transfer", "approve", "submit payment",
            "subscribe", "unsubscribe", "allow", "checkout", "check out", "confirm order", "post",
            "passwords", "wallet", "passkeys", "sign out", "purchase", "pay now", "confirm", "trust"
        ]

        mutating func observe(_ text: String, in box: CGRect) {
            guard !blocked else { return }
            let folded = text.folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive],
                                      locale: Locale(identifier: "en_US_POSIX"))
            let terms = folded.filter { $0 != "’" && $0 != "'" }
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            let line = terms.joined(separator: " ")
            if line.isEmpty { return }
            let phrase = " " + priorLine + " " + line + " "
            priorLine = line
            if Self.privatePrompts.contains(where: { phrase.contains(" " + $0 + " ") }) ||
                ["password", "passcode", "face id", "touch id", "card number", "cvv", "cvc"].contains(line) {
                blocked = true
                return
            }

            if box.midY > 0.63 {
                let letters = terms.joined()
                let patterns = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
                for (i, pattern) in patterns.enumerated() {
                    if letters.count >= 4 && (pattern.contains(letters) || letters.contains(pattern.prefix(4))) {
                        keyRows.insert(i)
                    }
                }
                if terms.contains("space") { softKeys.insert(0) }
                if terms.contains("123") || terms.contains("abc") { softKeys.insert(1) }
                if terms.contains("return") || terms.contains("search") || terms.contains("go") || terms.contains("done") || terms.contains("next") { softKeys.insert(2) }
            }

            if line == "cancel" { cancel = true }
            if ["ok", "allow", "delete", "confirm", "trust", "approve", "erase"].contains(line) { confirm = true }
            // Pad a text label into the likely button hit area. A matching
            // label elsewhere does not globally block navigation (e.g. Wallet
            // or Passwords among Spotlight suggestions).
            if Self.actions.contains(where: { line == $0 || line.hasPrefix($0 + " ") }) {
                dangerous.append(box.insetBy(dx: -0.045, dy: -0.017))
            }
        }

        var verdict: Verdict {
            Verdict(clear: !blocked && !(cancel && confirm),
                    keyboard: keyRows.count >= 2 || softKeys.count >= 2 ||
                              (!keyRows.isEmpty && !softKeys.isEmpty),
                    protected: dangerous)
        }
    }
}
