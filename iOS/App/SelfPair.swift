import Foundation
@preconcurrency import BackgroundTasks
import Darwin
import Network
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
    private let hold = PairingHold()

    func start(completion: @escaping (Result<Data, Error>) -> Void) {
        guard token == nil else { completion(.failure(FlightFault.pairSetup)); return }
        let app = UIApplication.shared
        guard app.applicationState == .active, app.isProtectedDataAvailable else {
            completion(.failure(FlightFault.pairLocked)); return
        }
        let id = UUID()
        token = id
        // iOS gives an app about half a minute in the background. Opening
        // Settings and finding Developer Mode often takes longer, so ask for a
        // visible continued task. It shows progress and the owner can stop it.
        let extended = hold.begin { [weak self] in self?.finish(id, .failure(FlightFault.pairTimeout)) }
        deadline = .now + .seconds(PairingHold.limit)
        self.completion = completion
        NotificationCenter.default.addObserver(self, selector: #selector(locked),
            name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        background = app.beginBackgroundTask(withName: "Pair this iPhone") { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Once iOS runs the continued task it keeps the app awake.
                if self.hold.running { self.release() }
                else { self.finish(id, .failure(FlightFault.pairTimeout)) }
            }
        }
        guard background != .invalid || extended else { finish(id, .failure(FlightFault.pairTimeout)); return }
        // Keep the attempt alive until a result or the deadline. iOS may end
        // background execution sooner while Settings is in front.
        timer = Task { [self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            // Nobody could have seen the invitation without Local Network.
            let denied = await FlightPort.look(timeout: 1).denied
            finish(id, .failure(denied ? FlightFault.localNetwork : FlightFault.pairTimeout))
        }
        Task { [weak self] in
            guard await Self.onWiFi() else { self?.finish(id, .failure(FlightFault.pairWiFi)); return }
            guard self?.token == id else { return }
            runPairWorker { [weak self] in
                let prepared = Result { try PairHost() }
                Task { @MainActor [weak self] in
                    guard let self, self.token == id else { return }
                    do { try self.advertise(prepared.get(), id: id) }
                    catch { self.finish(id, .failure(error)) }
                }
            }
        }
    }

    /// Settings only finds a pairing host over Wi-Fi. Say so before waiting.
    private static func onWiFi() async -> Bool {
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        defer { monitor.cancel() }
        let first = AsyncStream<Bool> { stream in
            monitor.pathUpdateHandler = { stream.yield($0.status == .satisfied); stream.finish() }
            monitor.start(queue: .global(qos: .userInitiated))
        }
        for await joined in first { return joined }
        return true
    }

    func cancel() {
        if let id = token { finish(id, .failure(CancellationError())) }
    }

    @objc private func locked() {
        if let id = token { finish(id, .failure(FlightFault.pairLocked)) }
    }

    private func advertise(_ host: PairHost, id: UUID) throws {
        guard ContinuousClock.now < deadline else { throw FlightFault.pairTimeout }
        let (fd, port) = try Self.listen()
        let incoming = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        listener = incoming
        incoming.setCancelHandler { Darwin.close(fd) }
        incoming.setEventHandler { [weak self] in
            guard let self, self.token == id, self.listener != nil, self.connection == nil else { return }
            guard ContinuousClock.now < self.deadline else {
                self.finish(id, .failure(FlightFault.pairTimeout))
                return
            }
            let client = Darwin.accept(fd, nil, nil)
            guard client >= 0 else {
                if errno != EAGAIN && errno != EINTR && errno != ECONNABORTED {
                    self.finish(id, .failure(FlightFault.pairSetup))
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
        guard publication.setTXTRecord(host.txt) else { throw FlightFault.localNetwork }
        publication.publish(options: .noAutoRename)
    }

    func netServiceDidPublish(_ sender: NetService) {
        if sender === service { onPublished?() }
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        if sender === service, let id = token { finish(id, .failure(FlightFault.localNetwork)) }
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
        // Save synchronously before releasing the limited background time.
        var outcome = result
        if !UIApplication.shared.isProtectedDataAvailable { outcome = .failure(FlightFault.pairLocked) }
        else if ContinuousClock.now >= deadline { outcome = .failure(FlightFault.pairTimeout) }
        callback?(outcome)
        if case .success = outcome { hold.end(paired: true) } else { hold.end(paired: false) }
        release()
    }

    private func release() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    private static func listen() throws -> (Int32, UInt16) {
        let fd = Darwin.socket(AF_INET6, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { throw FlightFault.pairSetup }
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
              }), address.sin6_port != 0, Darwin.listen(fd, 4) == 0 else { throw FlightFault.pairSetup }
        keep = true
        return (fd, UInt16(bigEndian: address.sin6_port))
    }
}

/// Keeps pairing alive while the owner is in Settings, using the public task
/// for work a person started. iOS shows it with progress and a Stop button.
@MainActor private final class PairingHold {
    static let limit = 240
    private static let identifier = (Bundle.main.bundleIdentifier ?? "") + ".pairing.session"
    // iOS ends the app if one identifier is registered twice, so ask only once.
    private static var registered: Bool?
    private static weak var current: PairingHold?
    private var task: BGContinuedProcessingTask?
    private var expired: (() -> Void)?
    private var ticking: Task<Void, Never>?
    private var waiting = false
    var running: Bool { task != nil }

    func begin(expired: @escaping () -> Void) -> Bool {
        if Self.registered == nil {
            Self.registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
                MainActor.assumeIsolated {
                    guard let task = task as? BGContinuedProcessingTask, let hold = Self.current, hold.waiting else {
                        task.setTaskCompleted(success: false)
                        return
                    }
                    hold.attach(task)
                }
            }
        }
        guard Self.registered == true else { return false }
        self.expired = expired
        Self.current = self
        waiting = true
        let request = BGContinuedProcessingTaskRequest(identifier: Self.identifier, title: "Pair with Mobile Dive",
            subtitle: "Settings › Privacy & Security › Developer Mode")
        request.strategy = .fail
        // If iOS declines, the short background allowance still applies and its
        // own expiration ends the attempt.
        DispatchQueue.global(qos: .userInitiated).async {
            BGTaskScheduler.shared.submitTaskRequest(request) { _ in }
        }
        return true
    }
    private func attach(_ next: BGContinuedProcessingTask) {
        task = next
        next.progress.totalUnitCount = Int64(Self.limit)
        next.expirationHandler = { [weak self] in
            Task { @MainActor in
                guard let self, self.waiting else { return }
                self.expired?()
            }
        }
        // The bar shows how much of the waiting time has passed.
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let task = self?.task, task.progress.completedUnitCount < Int64(Self.limit - 1) else { return }
                task.progress.completedUnitCount += 1
            }
        }
    }
    func end(paired: Bool) {
        guard waiting else { return }
        waiting = false
        expired = nil
        ticking?.cancel()
        ticking = nil
        guard let task else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
            return
        }
        if paired { task.updateTitle("Paired", subtitle: "Return to Mobile Dive") }
        task.progress.completedUnitCount = task.progress.totalUnitCount
        task.setTaskCompleted(success: paired)
        self.task = nil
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
            throw FlightFault.pairSetup
        }
        guard let identity = host, let service, let bytes, count > 0, count <= 16_384,
              let instance = String(validatingCString: service), !instance.isEmpty else { throw FlightFault.pairSetup }
        let dict = try? PropertyListSerialization.propertyList(from: Data(bytes: bytes, count: Int(count)), format: nil)
        guard let fields = dict as? [String: String], !fields.isEmpty else { throw FlightFault.pairSetup }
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
            throw FlightFault.pairDeclined
        }
        guard let result else { throw FlightFault.pairDeclined }
        if let e = rp_pairing_file_to_bytes(result, &bytes, &count) {
            idevice_error_free(e)
            throw FlightFault.pairDeclined
        }
        guard let record = bytes, count > 0, count < 65_536 else { throw FlightFault.pairDeclined }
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
