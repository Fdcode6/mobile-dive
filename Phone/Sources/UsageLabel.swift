import Foundation

/// Applied only to Skydive's own Usage accessibility element. A low
/// percentage by itself is advisory and must not prevent a session.
enum UsageLabel {
  static func isPaused(_ raw: String) -> Bool {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return text == "paused" || text.hasPrefix("paused ") || text.hasPrefix("paused·")
      || text.hasPrefix("usage limit reached") || text.hasPrefix("weekly limit reached")
  }
}
