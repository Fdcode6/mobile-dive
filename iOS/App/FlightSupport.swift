import Foundation

/// No filesystem heuristic or connection error can establish that the developer
/// image is missing. Only an authenticated inventory can offer installation.
enum FlightSupport: Int32, Sendable {
    case unknown = 0, ready, missing, alreadyInstalled
    case inventory, noMounter, legacyInventory, partial, developerDisabled, developerUnknown
}

enum SupportStep: Equatable {
    case idle, offer, checking, downloading(Int), signing, installing, verifying
    // Byte counts drive the transfer portion. Leave room for the device
    // to sign, install and verify before the bar can reach its endpoint.
    var progress: Double? {
        switch self {
        case .idle, .offer: return nil
        case .checking: return 0.04
        case .downloading(let n): return 0.10 + 0.60 * Double(min(100, max(0,n))) / 100
        case .signing: return 0.75
        case .installing: return 0.82
        case .verifying: return 0.91
        }
    }
    var busy: Bool { progress != nil }
    var title: String? {
        switch self {
        case .idle: return nil
        case .offer: return "Set up iPhone controls"
        default: return "Preparing"
        }
    }
}

enum SupportIssue: Error, Equatable {
    case offer, wifi, service, existing, authorization, install, verify, interrupted, developerDisabled, mountCheck
    var message: String {
        switch self {
        case .developerDisabled: return "Turn on Developer Mode in Settings → Privacy & Security. Confirm after restarting, then check again."
        case .mountCheck: return "iOS couldn’t confirm which developer tools are installed. Keep the phone unlocked and check again on Wi-Fi."
        case .offer: return "This iPhone needs developer support."
        case .wifi: return "Join trusted Wi-Fi to set up controls. You can use cellular afterward."
        case .service: return "Couldn’t check developer support. Confirm Developer Mode is on, then check the connection again."
        case .existing: return "Developer support is already installed, but controls aren’t ready. Restart your iPhone and check again. You may need updated support from Xcode."
        case .authorization: return "Couldn’t request support for this device. Check the connection again on Wi-Fi."
        case .install: return "iOS didn’t confirm installation. Check the connection before trying again."
        case .verify: return "iOS is still preparing controls. Wait a moment, then check the connection again."
        case .interrupted: return "Setup paused. Return to Mobile Dive on Wi-Fi to check controls."
        }
    }
}
