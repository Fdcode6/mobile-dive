import Foundation

/// No filesystem heuristic or connection error can establish that the developer
/// image is missing. Only an authenticated inventory can offer installation.
enum FlightSupport: Int32, Sendable {
    case unknown = 0, ready, missing, alreadyInstalled
    case inventory, noMounter, legacyInventory, partial, developerDisabled, developerUnknown
}

enum SupportStep: Equatable {
    case idle, offer, checking, downloading(Int), connecting, signing, installing, verifying
    // Byte counts drive the transfer portion. Leave room for the device
    // to sign, install and verify before the bar can reach its endpoint.
    var progress: Double? {
        switch self {
        case .idle, .offer: return nil
        case .checking: return 0.04
        case .downloading(let n): return 0.10 + 0.60 * Double(min(100, max(0,n))) / 100
        case .connecting: return 0.72
        case .signing: return 0.78
        case .installing: return 0.84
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

/// The one expected way to stop: an authenticated inventory found no developer
/// image, so the owner can choose to install it. Everything else is a fault.
struct SupportOffer: Error {}

extension FlightSupport {
    var stage: String {
        switch self {
        case .unknown: return "image-unknown"
        case .ready: return "services-ready"
        case .missing: return "image-missing"
        case .alreadyInstalled: return "image-existing"
        case .inventory: return "cryptex-unavailable"
        case .noMounter: return "mounter-missing"
        case .legacyInventory: return "legacy-unavailable"
        case .partial: return "partial-services"
        case .developerDisabled: return "developer-disabled"
        case .developerUnknown: return "developer-unknown"
        }
    }
    /// Nil when there is nothing to explain.
    func fault(afterInstall: Bool) -> FlightFault? {
        switch self {
        case .ready, .missing: return nil
        case .developerDisabled: return .developerMode
        case _ where afterInstall: return .settling
        case .alreadyInstalled, .partial: return .existing
        case .unknown, .inventory, .noMounter, .legacyInventory, .developerUnknown: return .inventory
        }
    }
}
