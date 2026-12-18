import Foundation
import Network

/// A manual diagnostic for the *current phone only*. One normal greeting on the
/// known service port from the paired test setup. No key material, prompts,
/// peer discovery, pairing, tunnels or control requests. Never log the reply.
final class LocalHello {
    enum Family: String, CaseIterable { case v4 = "IPv4", v6 = "IPv6" }
    enum Result: String {
        case refused = "Connection refused"
        case unavailable = "Couldn’t connect"
        case timeout = "No connection in time"
        case silent = "Connected, no reply"
        case closed = "Connected, then closed"
        case invalid = "Unexpected reply"
        case hello = "Apple handshake reply"
    }
    private static let magic = Data("RPPairing".utf8)
    // Matches attempt_pair_verify in the pinned idevice library. No PairVerify
    // proof follows. Receipt of the envelope is not an authenticated session.
    private static let request: Data = {
        let body = Data(#"{"message":{"plain":{"_0":{"request":{"_0":{"handshake":{"_0":{"hostOptions":{"attemptPairVerify":true},"wireProtocolVersion":19}}}}}}},"originatedBy":"host","sequenceNumber":0}"#.utf8)
        return magic + Data([UInt8(body.count >> 8), UInt8(body.count & 255)]) + body
    }()
    private let connection: NWConnection
    private var started = false
    private var connected = false
    private var callback: ((Result) -> Void)?
    private var buffer = Data()
    private let timeout: Double

    init(_ family: Family) {
        connection = NWConnection(host: family == .v4 ? "127.0.0.1" : "::1", port: 49152, using: .tcp)
        timeout = 3
    }

    #if HELLO_TEST
    init(testPort: NWEndpoint.Port) {
        connection = NWConnection(host: "127.0.0.1", port: testPort, using: .tcp)
        timeout = 0.7
    }
    #endif

    func start(_ completion: @escaping (Result) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        precondition(!started)
        started = true
        callback = completion
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, callback != nil else { return }
            switch state {
            case .ready:
                guard !connected else { return }
                connected = true
                connection.send(content: Self.request, completion: .contentProcessed { [weak self] error in
                    guard let self, callback != nil else { return }
                    if error == nil { read() } else { finish(.closed) }
                })
            case .waiting(let error), .failed(let error):
                if connected { finish(.closed) }
                else if case .posix(.ECONNREFUSED) = error { finish(.refused) }
                else { finish(.unavailable) }
            default: break
            }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self else { return }
            finish(connected ? .silent : .timeout)
        }
    }

    func cancel() {
        callback = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        buffer.removeAll()
    }

    private func finish(_ result: Result) {
        let done = callback
        cancel()
        done?(result)
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, eof, error in
            guard let self, callback != nil else { return }
            if let data { buffer.append(data) }
            if let result = Self.classify(buffer) { finish(result) }
            else if eof || error != nil { finish(.closed) }
            else { read() }
        }
    }

    static func classify(_ packet: Data) -> Result? {
        let header = magic.count + 2
        guard packet.count >= header else { return nil }
        guard packet.starts(with: magic) else { return .invalid }
        let length = packet.prefix(header).suffix(2).reduce(0) { ($0 << 8) | Int($1) }
        guard length > 0, length <= 32768 else { return .invalid }
        guard packet.count >= header + length else { return nil }
        var value = try? JSONSerialization.jsonObject(with: packet.dropFirst(header).prefix(length))
        for key in ["message", "plain", "_0", "response", "_1", "handshake", "_0"] {
            value = (value as? [String: Any])?[key]
        }
        return value is [String: Any] ? .hello : .invalid
    }
}
