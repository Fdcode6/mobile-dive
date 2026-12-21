import Foundation
import Darwin
import UIKit

/// One user-initiated enrollment, authorized by the owner in iOS Settings.
/// The caller stores the completed record in Solo's private Keychain group.
/// This host is never advertised again. No secret is included in the UI.
@MainActor final class SelfPair: NSObject, @MainActor NetServiceDelegate {
    var onPublished: (() -> Void)?
    private var completion: ((Result<Data, Error>) -> Void)?
    private var token: UUID?
    private var timer: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant = .now
    private var background = UIBackgroundTaskIdentifier.invalid
    private var service: NetService?
    private var listener: DispatchSourceRead?
    private var connection: PairConnection?

    func start(completion: @escaping (Result<Data, Error>) -> Void) {
        guard token == nil else { completion(.failure(PairIssue.busy)); return }
        let app = UIApplication.shared
        guard app.applicationState == .active, app.isProtectedDataAvailable else {
            completion(.failure(PairIssue.locked)); return
        }
        let id = UUID()
        token = id
        deadline = .now + .seconds(75)
        self.completion = completion
        NotificationCenter.default.addObserver(self, selector: #selector(locked),
            name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        background = app.beginBackgroundTask(withName: "Pair this iPhone") { [weak self] in
            Task { @MainActor in self?.finish(id, .failure(PairIssue.timeout)) }
        }
        guard background != .invalid else { finish(id, .failure(PairIssue.timeout)); return }
        // Keep the attempt alive until a result or the deadline. iOS may end
        // background execution sooner while Settings is in front.
        timer = Task { [self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            finish(id, .failure(PairIssue.timeout))
        }
        runPairWorker { [weak self] in
            let prepared = Result { try PairHost() }
            Task { @MainActor [weak self] in
                guard let self, self.token == id else { return }
                do { try self.advertise(prepared.get(), id: id) }
                catch { self.finish(id, .failure(error)) }
            }
        }
    }

    func cancel() {
        if let id = token { finish(id, .failure(CancellationError())) }
    }

    @objc private func locked() {
        if let id = token { finish(id, .failure(PairIssue.locked)) }
    }

    private func advertise(_ host: PairHost, id: UUID) throws {
        guard ContinuousClock.now < deadline else { throw PairIssue.timeout }
        let (fd, port) = try Self.listen()
        let incoming = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        listener = incoming
        incoming.setCancelHandler { Darwin.close(fd) }
        incoming.setEventHandler { [weak self] in
            guard let self, self.token == id, self.listener != nil, self.connection == nil else { return }
            guard ContinuousClock.now < self.deadline else {
                self.finish(id, .failure(PairIssue.timeout))
                return
            }
            let client = Darwin.accept(fd, nil, nil)
            guard client >= 0 else {
                if errno != EAGAIN && errno != EINTR && errno != ECONNABORTED {
                    self.finish(id, .failure(PairIssue.network))
                }
                return
            }
            // Bonjour may be visible to peers on Wi-Fi. Reject remote endpoints
            // before passing the socket or any bytes to the pairing SDK.
            guard PhoneAddress.isLocal(client),
                  UIApplication.shared.isProtectedDataAvailable,
                  UIApplication.shared.applicationState != .active else {
                Darwin.close(client)
                return
            }
            let accepted = PairConnection(client)
            self.connection = accepted
            self.stopAdvertising()
            runPairWorker { [weak self] in
                let result = Result { try host.pair(accepted) }
                Task { @MainActor [weak self] in self?.finish(id, result) }
            }
        }
        incoming.resume()
        let publication = NetService(domain: "local.", type: "_remotepairing-pairable-host._tcp.",
                                     name: host.name, port: Int32(port))
        service = publication
        publication.delegate = self
        publication.includesPeerToPeer = false
        guard publication.setTXTRecord(host.txt) else { throw PairIssue.advertising }
        publication.publish(options: .noAutoRename)
    }

    func netServiceDidPublish(_ sender: NetService) {
        if sender === service { onPublished?() }
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        if sender === service, let id = token { finish(id, .failure(PairIssue.advertising)) }
    }

    private func stopAdvertising() {
        service?.delegate = nil
        service?.stop()
        service = nil
        listener?.cancel()
        listener = nil
    }

    private func finish(_ id: UUID, _ result: Result<Data, Error>) {
        guard token == id else { return }
        token = nil
        let callback = completion
        completion = nil
        timer?.cancel()
        timer = nil
        NotificationCenter.default.removeObserver(self)
        stopAdvertising()
        connection?.interrupt()
        connection = nil
        let task = background
        background = .invalid
        // Save synchronously before releasing the limited background time.
        if !UIApplication.shared.isProtectedDataAvailable { callback?(.failure(PairIssue.locked)) }
        else if ContinuousClock.now >= deadline { callback?(.failure(PairIssue.timeout)) }
        else { callback?(result) }
        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
    }

    private static func listen() throws -> (Int32, UInt16) {
        let fd = Darwin.socket(AF_INET6, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { throw PairIssue.network }
        var keep = false
        defer { if !keep { Darwin.close(fd) } }
        var dual: Int32 = 0
        var address = sockaddr_in6()
        var size = socklen_t(MemoryLayout<sockaddr_in6>.size)
        address.sin6_len = UInt8(size)
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_addr = in6addr_any
        guard Darwin.setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &dual, socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              withUnsafeMutablePointer(to: &address, { p in
                  p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                      Darwin.bind(fd, $0, size) == 0 && Darwin.getsockname(fd, $0, &size) == 0
                  }
              }), address.sin6_port != 0, Darwin.listen(fd, 4) == 0 else { throw PairIssue.network }
        keep = true
        return (fd, UInt16(bigEndian: address.sin6_port))
    }
}

private enum PairIssue: LocalizedError {
    case busy, locked, timeout, network, advertising, setup, declined
    var errorDescription: String? {
        switch self {
        case .busy: return "Pairing is already in progress."
        case .locked: return "Unlock this iPhone and try pairing again."
        case .timeout: return "Pairing timed out. Start again and choose Mobile Dive in Developer Mode."
        case .network: return "Join Wi-Fi and try again."
        case .advertising: return "Allow Local Network for Mobile Dive in Settings and check that Wi-Fi is on."
        case .setup: return "Couldn’t prepare pairing. Try again."
        case .declined: return "Pairing didn’t finish. Choose Mobile Dive in Developer Mode and confirm on this iPhone."
        }
    }
}

/// The SDK blocks on its own copy of the accepted fd. shutdown interrupts
/// both descriptors. The original stays owned until the worker returns.
private final class PairConnection: @unchecked Sendable {
    let fd: Int32
    init(_ fd: Int32) { self.fd = fd }
    func interrupt() { _ = Darwin.shutdown(fd, SHUT_RDWR) }
    deinit { Darwin.close(fd) }
}

private func runPairWorker(_ work: @escaping @Sendable () -> Void) {
    let thread = Thread(block: work)
    thread.name = "Mobile Dive local pairing"
    thread.qualityOfService = .userInitiated
    thread.stackSize = 8 * 1024 * 1024
    thread.start()
}

/// The identity is created once on a worker and is used by one connection.
/// Its lifetime extends through the blocking SDK call, even on cancellation.
private final class PairHost: @unchecked Sendable {
    private let handle: OpaquePointer
    let name: String
    let txt: Data

    init() throws {
        var host: OpaquePointer?
        var service: UnsafeMutablePointer<CChar>?
        var bytes: UnsafeMutablePointer<UInt8>?
        var count: UInt = 0
        defer {
            if let host { pairable_host_free(host) }
            if let service { idevice_string_free(service) }
            if let bytes { idevice_data_free(bytes, count) }
        }
        // iOS 27 Settings handles the owner's authorization for this same-
        // device mode. Do not request a PIN or a re-advertising identity.
        if let e = pairable_host_prepare("Mobile Dive", nil, true, &host, &service, &bytes, &count, nil) {
            idevice_error_free(e)
            throw PairIssue.setup
        }
        guard let identity = host, let service, let bytes, count > 0, count <= 16_384,
              let instance = String(validatingCString: service), !instance.isEmpty else { throw PairIssue.setup }
        let dict = try? PropertyListSerialization.propertyList(from: Data(bytes: bytes, count: Int(count)), format: nil)
        guard let fields = dict as? [String: String], !fields.isEmpty else { throw PairIssue.setup }
        txt = NetService.data(fromTXTRecord: fields.mapValues { Data($0.utf8) })
        name = instance
        handle = identity
        host = nil
    }
    deinit { pairable_host_free(handle) }

    func pair(_ peer: PairConnection) throws -> Data {
        var result: OpaquePointer?
        var bytes: UnsafeMutablePointer<UInt8>?
        var count: UInt = 0
        defer {
            if let bytes { Self.erase(bytes, count) }
            if let result { rp_pairing_file_free(result) }
        }
        if let e = pairable_host_accept_fd(handle, peer.fd, nil, nil, nil, &result) {
            idevice_error_free(e)
            throw PairIssue.declined
        }
        guard let result else { throw PairIssue.declined }
        if let e = rp_pairing_file_to_bytes(result, &bytes, &count) {
            idevice_error_free(e)
            throw PairIssue.declined
        }
        guard let record = bytes, count > 0, count < 65_536 else { throw PairIssue.declined }
        // Transfer ownership of the serialized record instead of creating a
        // second heap copy. Also wipe failed, late or cancelled results.
        bytes = nil
        return Data(bytesNoCopy: record, count: Int(count), deallocator: .custom { address, length in
            Self.erase(address.assumingMemoryBound(to: UInt8.self), UInt(length))
        })
    }

    private static func erase(_ pointer: UnsafeMutablePointer<UInt8>, _ count: UInt) {
        _ = memset_s(pointer, Int(count), 0, Int(count))
        idevice_data_free(pointer, count)
    }
}

private enum PhoneAddress {
    static func isLocal(_ fd: Int32) -> Bool {
        guard let peer = endpoint(fd, peer: true), let local = endpoint(fd, peer: false) else { return false }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return false }
        defer { freeifaddrs(first) }
        var addresses = Set<Data>()
        for item in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = item.pointee
            guard interface.ifa_flags & UInt32(IFF_UP) != 0,
                  let addr = interface.ifa_addr, let ip = canonical(UnsafePointer(addr)) else { continue }
            addresses.insert(ip)
        }
        return addresses.contains(peer) && addresses.contains(local)
    }

    private static func endpoint(_ fd: Int32, peer: Bool) -> Data? {
        var address = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        return withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
                let code = peer ? getpeername(fd, ptr, &length) : getsockname(fd, ptr, &length)
                return code == 0 ? canonical(UnsafePointer(ptr)) : nil
            }
        }
    }

    private static func canonical(_ address: UnsafePointer<sockaddr>) -> Data? {
        let size = Int(address.pointee.sa_len)
        switch Int32(address.pointee.sa_family) {
        case AF_INET where size >= MemoryLayout<sockaddr_in>.size:
            var v4 = UnsafeRawPointer(address).load(as: sockaddr_in.self).sin_addr
            return withUnsafeBytes(of: &v4) { Data($0) }
        case AF_INET6 where size >= MemoryLayout<sockaddr_in6>.size:
            var v6 = UnsafeRawPointer(address).load(as: sockaddr_in6.self).sin6_addr
            var bytes = withUnsafeBytes(of: &v6) { Data($0) }
            if bytes.prefix(12) == Data(repeating: 0, count: 10) + Data([0xff,0xff]) {return Data(bytes.suffix(4))}
            // Darwin sometimes embeds an interface index in link-local IPs.
            if bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80 {bytes[2] = 0; bytes[3] = 0}
            return bytes
        default: return nil
        }
    }
}
