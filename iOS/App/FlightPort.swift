import Foundation
import Darwin
import dnssd

/// iOS starts its pairing service on the next free port, usually 49152, and a
/// different one when something else took that first. The only place it names
/// the port is its own Bonjour record, `_remotepairing._tcp`.
enum FlightPort {
    static let usual: UInt16 = 49152

    /// Every iPhone on the network advertises the same service. Only a record
    /// seen on the loopback interface is certain to be this phone's.
    struct Advert: Equatable, Sendable {
        let port: UInt16
        let local: Bool
    }
    struct Hints: Equatable, Sendable {
        var adverts = [Advert]()
        /// iOS refused the lookup because Local Network access is off.
        var denied = false
    }

    static func valid(_ port: UInt16) -> Bool { port >= usual && port != 62078 }

    /// Certain first, then likely. Another phone's port is only worth a try at
    /// the end, because a greeting there carries nothing about the pairing.
    static func order(_ hints: Hints, remembered: UInt16?) -> [UInt16] {
        let local = hints.adverts.filter(\.local).map(\.port)
        let others = hints.adverts.filter { !$0.local }.map(\.port)
        var seen = Set<UInt16>(), result = [UInt16]()
        for port in local + [remembered, usual].compactMap({ $0 }) + others.prefix(6)
        where valid(port) && seen.insert(port).inserted { result.append(port) }
        return result
    }

    // The port lasts until the phone restarts. Remember it with the boot time
    // so a stale one is never tried first.
    private static let portKey = "flight.port", bootKey = "flight.port.boot"
    static func bootTime() -> Int {
        var value = timeval(), size = MemoryLayout<timeval>.size
        return sysctlbyname("kern.boottime", &value, &size, nil, 0) == 0 ? Int(value.tv_sec) : 0
    }
    static func remember(_ port: UInt16, store: UserDefaults = .standard, boot: Int = bootTime()) {
        store.set(Int(port), forKey: portKey)
        store.set(boot, forKey: bootKey)
    }
    static func remembered(store: UserDefaults = .standard, boot: Int = bootTime()) -> UInt16? {
        // The clock can be corrected after a restart, which moves the boot time a little.
        guard boot > 0, abs(store.integer(forKey: bootKey) - boot) < 30,
              let port = UInt16(exactly: store.integer(forKey: portKey)), valid(port) else { return nil }
        return port
    }

    /// Reads service records only. It opens no connection to any device.
    static func look(timeout: Double = 2.5) async -> Hints {
        await withCheckedContinuation { reply in
            let search = PortSearch { reply.resume(returning: $0) }
            search.start(timeout: timeout)
        }
    }
}

/// All state is confined to one queue, which also delivers every callback.
private final class PortSearch: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Mobile Dive • pairing port")
    private let loopback = if_nametoindex("lo0")
    private var refs = [DNSServiceRef]()
    private var hints = FlightPort.Hints()
    private var reply: ((FlightPort.Hints) -> Void)?
    private var retained: Unmanaged<PortSearch>?

    init(_ reply: @escaping (FlightPort.Hints) -> Void) { self.reply = reply }

    func start(timeout: Double) {
        queue.async { [self] in
            let me = Unmanaged.passRetained(self)
            retained = me
            var ref: DNSServiceRef?
            let code = DNSServiceBrowse(&ref, 0, 0, "_remotepairing._tcp", "local.", { _, flags, interface, error, name, type, domain, context in
                guard let context, let name, let type, let domain else { return }
                let search = Unmanaged<PortSearch>.fromOpaque(context).takeUnretainedValue()
                search.found(flags, interface, error, name, type, domain)
            }, me.toOpaque())
            guard code == kDNSServiceErr_NoError, let ref else { failed(code); return finish() }
            refs.append(ref)
            DNSServiceSetDispatchQueue(ref, queue)
            queue.asyncAfter(deadline: .now() + timeout) { [self] in finish() }
        }
    }
    private func failed(_ code: DNSServiceErrorType) {
        if code == kDNSServiceErr_PolicyDenied || code == kDNSServiceErr_NoAuth { hints.denied = true }
    }
    private func found(_ flags: DNSServiceFlags, _ interface: UInt32, _ error: DNSServiceErrorType,
                       _ name: UnsafePointer<CChar>, _ type: UnsafePointer<CChar>, _ domain: UnsafePointer<CChar>) {
        guard reply != nil else { return }
        guard error == kDNSServiceErr_NoError else {
            failed(error)
            if hints.denied { finish() }
            return
        }
        guard flags & kDNSServiceFlagsAdd != 0, refs.count < 24, let retained else { return }
        var ref: DNSServiceRef?
        let code = DNSServiceResolve(&ref, 0, interface, name, type, domain, { _, _, interface, error, _, _, port, _, _, context in
            guard let context, error == kDNSServiceErr_NoError else { return }
            Unmanaged<PortSearch>.fromOpaque(context).takeUnretainedValue().resolved(UInt16(bigEndian: port), interface)
        }, retained.toOpaque())
        guard code == kDNSServiceErr_NoError, let ref else { return failed(code) }
        refs.append(ref)
        DNSServiceSetDispatchQueue(ref, queue)
    }
    private func resolved(_ port: UInt16, _ interface: UInt32) {
        guard reply != nil, FlightPort.valid(port) else { return }
        let advert = FlightPort.Advert(port: port, local: interface == loopback)
        if !hints.adverts.contains(advert) { hints.adverts.append(advert) }
        if advert.local { finish() }
    }
    private func finish() {
        guard let done = reply else { return }
        reply = nil
        // Deallocating on the callback queue means no callback can follow.
        refs.forEach(DNSServiceRefDeallocate)
        refs.removeAll()
        done(hints)
        retained?.release()
        retained = nil
    }
}

/// Whether this phone already reaches itself at 10.7.0.1 through a VPN the
/// owner is running. Clash, sing-box, Surge and similar apps can do this next
/// to a normal connection, so Mobile Dive doesn't have to replace them.
enum LoopbackProbe {
    static let peer = "10.7.0.1"

    /// iOS keeps tunnels of its own. Most have no IPv4 address, and the rest use
    /// 192.0.0.0/24, which is reserved for translating IPv4 on cellular.
    static func hasVPN() -> Bool { tunnels().contains(where: isVPN) }
    static func isVPN(_ address: [UInt8]) -> Bool {
        address.count == 4 && Array(address.prefix(3)) != [192, 0, 0] && address != [10, 7, 0, 2]
    }

    private static func tunnels() -> [[UInt8]] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(first) }
        return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap {
            let name = String(cString: $0.pointee.ifa_name)
            guard ["utun", "ipsec", "ppp"].contains(where: name.hasPrefix),
                  $0.pointee.ifa_flags & UInt32(IFF_UP) != 0, let address = $0.pointee.ifa_addr,
                  address.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
            var ip = UnsafeRawPointer(address).load(as: sockaddr_in.self).sin_addr
            return withUnsafeBytes(of: &ip) { Array($0) }
        }
    }

    /// Send a random value to a listener of our own through the address. It
    /// arrives only if the route really returns to this phone.
    static func returns(to address: String = peer, timeout: Int32 = 700) async -> Bool {
        await withCheckedContinuation { reply in
            Thread.detachNewThread { reply.resume(returning: check(address, timeout)) }
        }
    }
    private static func check(_ address: String, _ timeout: Int32) -> Bool {
        let listener = socket(AF_INET, SOCK_STREAM, 0), client = socket(AF_INET, SOCK_STREAM, 0)
        defer { if listener >= 0 { close(listener) }; if client >= 0 { close(client) } }
        guard listener >= 0, client >= 0 else { return false }
        for fd in [listener, client] {
            var on: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return false }
        }
        var here = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        here.sin_len = UInt8(size)
        here.sin_family = sa_family_t(AF_INET)
        guard name(&here, { bind(listener, $0, size) }) == 0, listen(listener, 1) == 0,
              name(&here, { getsockname(listener, $0, &size) }) == 0 else { return false }
        var there = here
        guard inet_pton(AF_INET, address, &there.sin_addr) == 1 else { return false }
        let began = DispatchTime.now().uptimeNanoseconds
        func left() -> Int32 { max(0, timeout - Int32((DispatchTime.now().uptimeNanoseconds - began) / 1_000_000)) }
        func ready(_ fd: Int32, _ events: Int32) -> Bool {
            var item = pollfd(fd: fd, events: Int16(events), revents: 0)
            return poll(&item, 1, left()) == 1 && item.revents & Int16(events) != 0
        }
        guard name(&there, { connect(client, $0, size) }) == 0 || errno == EINPROGRESS, ready(client, POLLOUT) else { return false }
        var token = [UInt8](repeating: 0, count: 16)
        arc4random_buf(&token, token.count)
        guard send(client, token, token.count, 0) == token.count, ready(listener, POLLIN) else { return false }
        let accepted = accept(listener, nil, nil)
        guard accepted >= 0 else { return false }
        defer { close(accepted) }
        guard ready(accepted, POLLIN) else { return false }
        var answer = [UInt8](repeating: 0, count: token.count)
        return recv(accepted, &answer, answer.count, MSG_WAITALL) == answer.count && answer == token
    }
    private static func name(_ address: inout sockaddr_in, _ use: (UnsafeMutablePointer<sockaddr>) -> Int32) -> Int32 {
        withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1, use) }
    }
}

enum DeveloperMode {
    /// Nil when iOS won't say. Never treat that as off.
    static func enabled() -> Bool? {
        var value: Int32 = 0, size = MemoryLayout<Int32>.size
        guard sysctlbyname("security.mac.amfi.developer_mode_status", &value, &size, nil, 0) == 0 else { return nil }
        return value != 0
    }
}
