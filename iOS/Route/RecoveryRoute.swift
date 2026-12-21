import Foundation

/// One local developer connection, with its follow-up tunnel. This route
/// never reads application payloads and never opens or forwards to a socket.
struct RecoveryRoute {
    static let interface = "10.7.0.2"
    static let destination = "10.7.0.1"
    static let hostMask = "255.255.255.255"
#if DIVE_FLIGHT
    static let lifetime = 720 // Ten-minute live session plus startup and teardown.
#else
    static let lifetime = 150
#endif
    static let service: UInt16 = 49152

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
        private var clients = Set<UInt16>()

        init(_ server: UInt16) { self.server = server }

        mutating func admits(_ packet: Endpoint) -> Bool {
            if packet.destination == server {
                if clients.contains(packet.source) { return true }
                guard packet.opening, clients.count < 8 else { return false }
                clients.insert(packet.source)
                return true
            }
            return packet.source == server && clients.contains(packet.destination)
        }
    }

    private var control = Service(Self.service)
    private var answered = false
    private var tunnel: Service?

#if DIVE_FLIGHT
    // Sticky milestones for this route only. No traffic content or endpoints
    // are included in the two-byte status response.
    private var milestones: UInt8 = 0

    func statusReply(to message: Data, active: Bool) -> Data? {
        guard active, message == Data([0x44, 1]) else { return nil }
        return Data([1, milestones])
    }

    mutating func recordRejection() {
        milestones |= (1 << 0) | (1 << 7)
    }

    private mutating func recordAdmission(_ ports: Endpoint, packet: Data) {
        milestones |= 1 << 0
        if ports.destination == Self.service {
            if ports.opening { milestones |= 1 << 1 }
        } else if ports.source == Self.service {
            milestones |= 1 << 2
            // inspect has already validated the TCP header, including flags.
            if packet[packet.startIndex + 33] & 0x04 != 0 { milestones |= 1 << 3 }
            if ports.replyData { milestones |= 1 << 4 }
        } else if ports.source == tunnel?.server {
            milestones |= 1 << 6
        } else if ports.opening {
            milestones |= 1 << 5
        }
    }
#endif

    private mutating func admit(_ packet: Data) -> Endpoint? {
        guard let ports = packet.withUnsafeBytes(Self.inspect) else { return nil }
        if ports.destination == Self.service || ports.source == Self.service {
            guard control.admits(ports) else { return nil }
            if ports.source == Self.service && ports.replyData { answered = true }
        } else {
            // The service opens one new high-numbered port for the actual
            // tunnel. No arbitrary second destination, even during a retry.
            guard answered else { return nil }
            if tunnel == nil {
                guard ports.opening else { return nil }
                tunnel = Service(ports.destination)
            }
            guard tunnel?.admits(ports) == true else { return nil }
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
        guard source >= service, destination >= service, source != destination,
              tcpBytes >= 20, 20 + tcpBytes <= bytes.count,
              syn || ack || rst, !(syn && (fin || rst)), !(rst && fin) else { return nil }
        return Endpoint(source: source, destination: destination,
                        opening: syn && !ack,
                        replyData: ack && !rst && bytes.count > 20 + tcpBytes)
    }
}
