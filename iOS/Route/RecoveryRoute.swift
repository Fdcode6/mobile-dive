import Foundation

/// How long the route stays without its app, so it ends by itself if that stops
/// or crashes. A call has no other time limit here.
struct RouteLease {
    private(set) var end: ContinuousClock.Instant
    init(from now: ContinuousClock.Instant) { end = now + .seconds(RecoveryRoute.lifetime) }
    mutating func renew(at now: ContinuousClock.Instant) { if now < end { self = Self(from: now) } }
    func left(at now: ContinuousClock.Instant) -> Double { max(0, (end - now) / .seconds(1)) }
}

/// One local developer service, with the follow-up tunnels it opens. This route
/// never reads application payloads and never opens or forwards to a socket.
/// Both ends are always this phone.
struct RecoveryRoute {
    static let interface = "10.7.0.2"
    static let destination = "10.7.0.1"
    static let hostMask = "255.255.255.255"
#if DIVE_FLIGHT
    static let lifetime = 900 // Since the app last asked. It asks all through a call.
#else
    static let lifetime = 150
#endif
    /// iOS gives the pairing service the next free port from here up. It is
    /// usually the first one, and a different one once something else has it.
    static let lowestPort: UInt16 = 49152
    private static let lockdown: UInt16 = 62078
    static let searchLimit = 45 // Seconds. Only while the app looks for the port.

    static func acceptsService(_ port: UInt16) -> Bool {
        port >= lowestPort && port != lockdown
    }

    static func acceptsStart(_ token: String?) -> Bool {
        guard let token, token.utf8.count == 36 else { return false }
        return UUID(uuidString: token) != nil
    }

    private struct Endpoint {
        let source: UInt16
        let destination: UInt16
        let opening: Bool
        let replyData: Bool
    }

    /// Account for both directions. Only the client can open a new stream.
    /// Keep prior ports briefly for retransmissions and final FIN/ACK traffic.
    private struct Service {
        let server: UInt16
        private let limit: Int
        private var clients = Set<UInt16>()

        init(_ server: UInt16, limit: Int = 8) { self.server = server; self.limit = limit }

        mutating func admits(_ packet: Endpoint) -> Bool {
            if packet.destination == server {
                if clients.contains(packet.source) { return true }
                guard packet.opening, clients.count < limit else { return false }
                clients.insert(packet.source)
                return true
            }
            return packet.source == server && clients.contains(packet.destination)
        }
    }

    private(set) var service: UInt16
    private var control: Service
    private var answered = false
    // The service names a new port for every tunnel. Keep the last few, so a
    // replacement connection opens while the previous one is still closing.
    private var tunnels = [Service]()
    private static let tunnelLimit = 4
    private(set) var searching = false

    init(service: UInt16 = RecoveryRoute.lowestPort) {
        self.service = service
        control = Self.control(service)
    }
    private static func control(_ port: UInt16) -> Service { Service(port, limit: 48) }

    /// Follow the pairing service to the port it is actually using.
    mutating func use(_ port: UInt16) -> Bool {
        guard Self.acceptsService(port) else { return false }
        searching = false
        guard port != service else { return true }
        service = port
        control = Self.control(port)
        answered = false
        tunnels.removeAll()
        return true
    }
    mutating func search(_ on: Bool) { searching = on }

#if DIVE_FLIGHT
    // Sticky milestones for this route only. No traffic content or endpoints
    // are included in the two-byte status response.
    private var milestones: UInt8 = 0

    func statusReply(to message: Data, active: Bool) -> Data? {
        guard active, message == Data([0x44, 1]) else { return nil }
        return Data([1, milestones])
    }

    /// 2 names the service's port, 3 opens or closes the port search. Nothing
    /// else about the route can change while it runs.
    mutating func command(_ message: Data, active: Bool) -> Data? {
        let bytes = [UInt8](message)
        guard active, bytes.count >= 3, bytes[0] == 0x44 else { return nil }
        switch (bytes[1], bytes.count) {
        case (2, 4):
            guard use(UInt16(bytes[2]) << 8 | UInt16(bytes[3])) else { return nil }
        case (3, 3) where bytes[2] < 2:
            search(bytes[2] == 1)
        default: return nil
        }
        return Data([1, bytes[1]])
    }

    mutating func recordRejection() {
        milestones |= (1 << 0) | (1 << 7)
    }

    private mutating func recordAdmission(_ ports: Endpoint, packet: Data) {
        milestones |= 1 << 0
        if ports.destination == service {
            if ports.opening { milestones |= 1 << 1 }
        } else if ports.source == service {
            milestones |= 1 << 2
            // inspect has already validated the TCP header, including flags.
            if packet[packet.startIndex + 33] & 0x04 != 0 { milestones |= 1 << 3 }
            if ports.replyData { milestones |= 1 << 4 }
        } else if tunnels.contains(where: { $0.server == ports.source }) {
            milestones |= 1 << 6
        } else if ports.opening {
            milestones |= 1 << 5
        }
    }
#endif

    private mutating func admit(_ packet: Data) -> Endpoint? {
        guard let ports = packet.withUnsafeBytes(Self.inspect) else { return nil }
        // While the app looks for the service, any of this phone's own high
        // ports may be greeted. The provider ends this after a short limit.
        if searching { return ports }
        if ports.destination == service || ports.source == service {
            guard control.admits(ports) else { return nil }
            if ports.source == service && ports.replyData { answered = true }
        } else {
            // The service opens one new high-numbered port for each tunnel.
            // Nothing else can be reached until it has answered.
            guard answered else { return nil }
            for index in tunnels.indices where tunnels[index].admits(ports) { return ports }
            guard ports.opening, !tunnels.contains(where: { $0.server == ports.destination }) else { return nil }
            var next = Service(ports.destination)
            guard next.admits(ports) else { return nil }
            if tunnels.count == Self.tunnelLimit { tunnels.removeFirst() }
            tunnels.append(next)
        }
        return ports
    }

    mutating func reflect(_ packet: Data) -> Data? {
        guard let ports = admit(packet) else {
#if DIVE_FLIGHT
            recordRejection()
#endif
            return nil
        }
#if DIVE_FLIGHT
        recordAdmission(ports, packet: packet)
#endif
        var result = packet
        result.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            // Only the final octet differs. Reordering the same address
            // words preserves the IPv4 and TCP pseudo-header checksums.
            bytes.swapAt(15, 19)
        }
        return result
    }

    private static func inspect(_ bytes: UnsafeRawBufferPointer) -> Endpoint? {
        func word(_ i: Int) -> UInt16 { UInt16(bytes[i]) << 8 | UInt16(bytes[i+1]) }
        // Plain IPv4/TCP, length as sent, no IP options, no fragments.
        guard bytes.count >= 40, bytes[0] == 0x45,
              Int(word(2)) == bytes.count, word(6) & 0xbfff == 0,
              bytes[8] != 0, bytes[9] == 6,
              word(12) == 0x0a07, word(14) == 2,
              word(16) == 0x0a07, word(18) == 1 else { return nil }
        let source = word(20), destination = word(22)
        let tcpBytes = Int(bytes[32] >> 4) * 4
        let flags = bytes[33]
        let syn = flags & 0x02 != 0, ack = flags & 0x10 != 0
        let rst = flags & 0x04 != 0, fin = flags & 0x01 != 0
        guard acceptsService(source), acceptsService(destination), source != destination,
              tcpBytes >= 20, 20 + tcpBytes <= bytes.count,
              syn || ack || rst, !(syn && (fin || rst)), !(rst && fin) else { return nil }
        return Endpoint(source: source, destination: destination,
                        opening: syn && !ack,
                        replyData: ack && !rst && bytes.count > 20 + tcpBytes)
    }
}
