import Foundation
import Darwin
@preconcurrency import NetworkExtension

/// Temporary, local-only user-initiated developer-image recovery.
final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    private enum Failure: Error {
        case startFromSolo, alreadyStarted, stopped, expired, packetWriteFailed
    }

    // Lifecycle callbacks and packet processing all run on this queue.
    private let queue = DispatchQueue(label: "local.divelab.solo.recovery.route")
    private var generation: UUID?
    private var deadline: ContinuousClock.Instant?
    private var route = RecoveryRoute()
    private var pendingStart: ((Error?) -> Void)?

    override func startTunnel(options: [String: NSObject]?,
                              completionHandler: @escaping @Sendable (Error?) -> Void) {
        guard RecoveryRoute.acceptsStart(options?["session"] as? String) else {
            completionHandler(Failure.startFromSolo)
            return
        }
        queue.async { [self] in
            guard generation == nil else {
                completionHandler(Failure.alreadyStarted)
                return
            }
            let id = UUID()
            generation = id
            pendingStart = completionHandler
            let seconds = RecoveryRoute.lifetime
            deadline = .now + .seconds(seconds)
            queue.asyncAfter(wallDeadline: .now() + .seconds(seconds)) { [weak self] in
                self?.fail(id, Failure.expired)
            }

            let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: RecoveryRoute.destination)
            let ipv4 = NEIPv4Settings(addresses: [RecoveryRoute.interface],
                                      subnetMasks: [RecoveryRoute.hostMask])
            ipv4.includedRoutes = [NEIPv4Route(destinationAddress: RecoveryRoute.destination,
                                               subnetMask: RecoveryRoute.hostMask)]
            settings.ipv4Settings = ipv4
            settings.mtu = 1500
            setTunnelNetworkSettings(settings) { error in
                self.queue.async {
                    guard self.generation == id else { return }
                    if let error {
                        self.fail(id, error)
                        return
                    }
                    guard self.inTime(id) else { return }
                    let completion = self.pendingStart
                    self.pendingStart = nil
                    self.read(id)
                    completion?(nil)
                }
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason,
                             completionHandler: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            let startup = reset()
            startup?(Failure.stopped)
            completionHandler()
        }
    }

#if DIVE_FLIGHT
    override func handleAppMessage(_ messageData: Data,
                                   completionHandler: (@Sendable (Data?) -> Void)? = nil) {
        guard let completionHandler else { return }
        queue.async { [self] in
            let active = generation != nil && pendingStart == nil &&
                deadline.map { ContinuousClock.now < $0 } == true
            completionHandler(route.statusReply(to: messageData, active: active))
        }
    }
#endif

    private func reset() -> ((Error?) -> Void)? {
        let startup = pendingStart
        pendingStart = nil
        generation = nil
        deadline = nil
        route = RecoveryRoute()
        return startup
    }

    private func fail(_ id: UUID, _ error: Error) {
        guard generation == id else { return }
        if let startup = reset() { startup(error) }
        else { cancelTunnelWithError(error) }
    }

    private func inTime(_ id: UUID) -> Bool {
        guard generation == id, let deadline else { return false }
        guard ContinuousClock.now < deadline else {
            fail(id, Failure.expired)
            return false
        }
        return true
    }

    private func read(_ id: UUID) {
        packetFlow.readPackets { [weak self] packets, families in
            guard let self else { return }
            self.queue.async {
                guard self.inTime(id) else { return }
                var accepted = [Data]()
#if DIVE_FLIGHT
                if packets.count > families.count { self.route.recordRejection() }
#endif
                for (data, family) in zip(packets, families) {
                    guard family.int32Value == AF_INET else {
#if DIVE_FLIGHT
                        self.route.recordRejection()
#endif
                        continue
                    }
                    if let response = self.route.reflect(data) { accepted.append(response) }
                }
                if !accepted.isEmpty {
                    let protocols = Array(repeating: NSNumber(value: AF_INET), count: accepted.count)
                    guard self.packetFlow.writePackets(accepted, withProtocols: protocols) else {
                        self.fail(id, Failure.packetWriteFailed)
                        return
                    }
                }
                self.read(id)
            }
        }
    }
}
