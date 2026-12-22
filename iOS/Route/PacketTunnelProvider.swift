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
    private var lease: RouteLease?
    private var route = RecoveryRoute()
    private var pendingStart: ((Error?) -> Void)?
#if DIVE_FLIGHT
    private var searchRound: UInt = 0
#endif

    override func startTunnel(options: [String: NSObject]?,
                              completionHandler: @escaping @Sendable (Error?) -> Void) {
        guard RecoveryRoute.acceptsStart(options?["session"] as? String) else {
            completionHandler(Failure.startFromSolo)
            return
        }
        let asked = (options?["service"] as? NSNumber)?.uint16Value ?? RecoveryRoute.lowestPort
        let service = RecoveryRoute.acceptsService(asked) ? asked : RecoveryRoute.lowestPort
        queue.async { [self] in
            guard generation == nil else {
                completionHandler(Failure.alreadyStarted)
                return
            }
            let id = UUID()
            generation = id
            route = RecoveryRoute(service: service)
            pendingStart = completionHandler
            lease = RouteLease(from: .now)
            expire(id)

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
            let active = generation != nil && pendingStart == nil && (lease?.left(at: .now) ?? 0) > 0
            if let status = route.statusReply(to: messageData, active: active) {
                lease?.renew(at: .now)
                completionHandler(status)
                return
            }
            let reply = route.command(messageData, active: active)
            searchRound &+= 1
            if route.searching, let id = generation {
                // Never leave the search open if the app stops or crashes.
                let round = searchRound
                queue.asyncAfter(deadline: .now() + .seconds(RecoveryRoute.searchLimit)) { [weak self] in
                    guard let self, self.generation == id, self.searchRound == round else { return }
                    self.route.search(false)
                }
            }
            completionHandler(reply)
        }
    }
#endif

    private func reset() -> ((Error?) -> Void)? {
        let startup = pendingStart
        pendingStart = nil
        generation = nil
        lease = nil
        route = RecoveryRoute()
        return startup
    }

    private func fail(_ id: UUID, _ error: Error) {
        guard generation == id else { return }
        if let startup = reset() { startup(error) }
        else { cancelTunnelWithError(error) }
    }

    /// Looks again when the lease would end. By then the app may have renewed it.
    private func expire(_ id: UUID) {
        guard inTime(id), let lease else { return }
        queue.asyncAfter(wallDeadline: .now() + lease.left(at: .now) + 0.1) { [weak self] in self?.expire(id) }
    }

    private func inTime(_ id: UUID) -> Bool {
        guard generation == id, let lease else { return false }
        guard lease.left(at: .now) > 0 else {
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
