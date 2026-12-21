import Foundation

/// Coarse outcomes only. The C error may contain personal device data.
/// Never return it to the caller or retain it in the diagnostic report.
enum FlightOpening: String, Sendable {
    case ready, refused, unreachable, timeout, closed, pairing, identity, verification
    case listener, transport, discovery, context, local, unknown
    static func classify(_ s: String) -> Self {
        if s.hasPrefix("RemotePairing port:") {
            if s.contains("refused") || s.contains("os error 61)") { return .refused }
            if s.contains("timed out") { return .timeout }
            return .unreachable
        }
        if s.hasPrefix("RemotePairing address") { return .timeout }
        if s.hasPrefix("handshake:") { return .closed }
        if s.hasPrefix("this pairing doesn't hold") || s.hasPrefix("the device doesn't accept this pairing") { return .pairing }
        if s.hasPrefix("not the device") { return .identity }
        if s.hasPrefix("the pairing couldn't be verified") { return .verification }
        if s.hasPrefix("tunnel listener:") { return .listener }
        if s.hasPrefix("tunnel") { return .transport }
        if s.hasPrefix("RSD") { return .discovery }
        if s=="timed out" { return .unknown }
        return .local
    }

    // These failures precede creation of a follow-up service. A second
    // connection cannot change the route's pinned destination after auth.
    var canRetry: Bool {
        switch self {
        case .refused, .unreachable, .timeout, .closed: return true
        default: return false
        }
    }

    var message: String {
        switch self {
        case .pairing: return "iOS no longer recognizes this pairing. Reconnect on Wi-Fi to restore controls."
        case .identity: return "Couldn’t confirm this iPhone’s identity. Control stopped."
        case .verification: return "Pairing verification didn’t finish. Keep the phone unlocked and try again."
        case .refused, .closed: return "iOS declined a new control connection. Reconnect to trusted Wi-Fi and try again."
        case .timeout, .unreachable: return "The local control service didn’t respond. Check the network and try again."
        case .listener, .transport, .discovery: return "The developer connection didn’t finish opening. Try again with the phone unlocked."
        default: return "Couldn’t open iPhone controls. Try again with the phone unlocked."
        }
    }
}
