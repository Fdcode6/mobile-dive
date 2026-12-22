import Foundation

/// Only the monitor initiates reconnection. A valid foreground read resets
/// the retry schedule. Input goes on while only the lookup is slow, as it is on
/// a heavy web page, and pauses once the connection itself has to be replaced.
/// Losing input does not terminate media sharing.
struct ControlRecovery {
    enum Action: Equatable { case poll, reopenContext, replaceDriver }
    private(set) var attempt = 0
    private var next = 0.0
    var paused: Bool { attempt >= 3 }
    static let expiry = 2.4
    mutating func step(at now: Double, lastValid: Double) -> Action {
        guard now - lastValid >= Self.expiry, now >= next else { return .poll }
        attempt += 1
        next = now + min(15, Double(attempt) * 2)
        return attempt % 3 == 0 ? .replaceDriver : .reopenContext
    }
    mutating func restored() {
        self = Self()
    }
}

/// Another app can take the microphone for a moment: a video starting, Siri, an
/// alarm. Ask for it back before giving up on the call.
struct MicWatch {
    enum Step: Equatable { case fine, reclaim, lost }
    static let limit = 20.0
    private var next = 0.0
    mutating func step(at now: Double, lastAudio: Double) -> Step {
        let quiet = now - lastAudio
        guard quiet > 1.2 else { next = 0; return .fine }
        guard quiet < Self.limit else { return .lost }
        guard now >= next else { return .fine }
        next = now + 1.5
        return .reclaim
    }
}
