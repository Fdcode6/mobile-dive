import Foundation

/// The step that opening a link had reached. Shared numbering with Reach.h.
enum FlightStage: Int32, Sendable, CaseIterable {
    case done = 0, pairing, dial, greeting, verify, listener, tunnelDial, tunnel, services
    var name: String {
        switch self {
        case .done: return "connected"
        case .pairing: return "saved-pairing"
        case .dial: return "dial"
        case .greeting: return "greeting"
        case .verify: return "pairing-check"
        case .listener: return "tunnel-request"
        case .tunnelDial: return "tunnel-dial"
        case .tunnel: return "tunnel-handshake"
        case .services: return "services"
        }
    }
}

enum FlightCause: Int32, Sendable, CaseIterable {
    case none = 0, refused, timeout, unreachable, closed, rejected, identity, unexpected
    case cancelled, internalError, denied, locked, developerMode, sockets
    var name: String {
        switch self {
        case .none: return "ok"
        case .refused: return "refused"
        case .timeout: return "no-answer"
        case .unreachable: return "unreachable"
        case .closed: return "closed"
        case .rejected: return "rejected"
        case .identity: return "other-identity"
        case .unexpected: return "unexpected-reply"
        case .cancelled: return "cancelled"
        case .internalError: return "internal"
        case .denied: return "not-permitted"
        case .locked: return "locked"
        case .developerMode: return "developer-mode-off"
        case .sockets: return "out-of-sockets"
        }
    }
}

/// Coarse outcomes only. The library reports numbers, so nothing from the
/// device can reach the interface or the diagnostic report.
enum FlightOpening: String, Sendable, CaseIterable {
    case ready, refused, unreachable, timeout, silent, pairing, identity, verification
    case listener, transport, discovery, locked, developerMode, local, stopped

    static func classify(_ stage: FlightStage, _ cause: FlightCause) -> Self {
        if cause == .cancelled { return .stopped }
        if cause == .locked { return .locked }
        if cause == .developerMode { return .developerMode }
        switch stage {
        case .done: return cause == .none ? .ready : .local
        case .pairing: return .pairing
        case .dial:
            switch cause {
            case .refused: return .refused
            case .timeout: return .timeout
            case .internalError, .sockets: return .local
            default: return .unreachable
            }
        // Whatever holds this port isn't the pairing service. It accepted the
        // connection and then said nothing, hung up or spoke another protocol.
        case .greeting: return .silent
        case .verify:
            switch cause {
            case .rejected: return .pairing
            case .identity: return .identity
            default: return .verification
            }
        case .listener: return .listener
        case .tunnelDial, .tunnel: return .transport
        case .services: return .discovery
        }
    }

    /// The pairing service wasn't behind this port. Nothing about the pairing
    /// was sent, so another port can be tried.
    var wrongDoor: Bool {
        switch self {
        case .refused, .unreachable, .timeout, .silent: return true
        default: return false
        }
    }
    /// The phone was recognized, then a later step stalled. A fresh route and
    /// one new connection are safe because no input has been sent.
    var stalled: Bool {
        switch self {
        case .verification, .listener, .transport, .discovery: return true
        default: return false
        }
    }
}

/// One try at one port.
struct FlightAttempt: Equatable, Sendable {
    var stage: FlightStage = .done
    var cause: FlightCause = .none
    var port: UInt16 = 0
    var milliseconds = 0
    var opening: FlightOpening { .classify(stage, cause) }
    static func at(_ stage: FlightStage, _ cause: FlightCause, port: UInt16 = 0, ms: Int = 0) -> Self {
        Self(stage: stage, cause: cause, port: port, milliseconds: ms)
    }
    /// For the report. The port belongs to this phone and changes on restart.
    var line: String { "\(stage.name) \(cause.name) port \(port) \(milliseconds) ms" }
}
