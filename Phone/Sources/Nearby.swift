import Darwin
import Foundation
import Network
import RoamRunDevice

/// A hint for finding the device again. Trust comes exclusively from the
/// pinned Apple pairing key. Neither an IP address nor Bonjour authenticates it.
struct NearbyDevice: Codable, Equatable {
  let address: String
  let port: UInt16
  let instance: String?
}

enum NearbyNetwork {
  // Store scope indexes, not interface names, as expected by CoreDevice.
  static func canonical(_ address: String) -> String? {
    if let ip = IPv4Address(address), ip.debugDescription == address { return address }
    let parts = address.split(separator: "%", omittingEmptySubsequences: false)
    guard (1...2).contains(parts.count), let ip = IPv6Address(String(parts[0])),
      ip.asIPv4 == nil else { return nil }
    if !ip.isLinkLocal { return parts.count == 1 ? ip.debugDescription : nil }
    guard parts.count == 2 else { return nil }
    let zone = UInt32(parts[1]) ?? if_nametoindex(String(parts[1]))
    return zone > 0 ? "\(ip.debugDescription)%\(zone)" : nil
  }

  static func contains(_ raw: Data, network: Data, mask: Data) -> Bool {
    guard raw.count == network.count && raw.count == mask.count && !raw.isEmpty,
      mask.contains(where: { $0 != 0 }), raw != network else { return false }
    for i in 0..<mask.count where (raw[i] & mask[i]) != (network[i] & mask[i]) { return false }
    return true
  }

  /// Resolve only peers on a directly attached Wi-Fi or Ethernet network.
  /// In particular, a stale DHCP address must never take the default route.
  static func onLAN(_ text: String) -> Bool {
    guard let canonical = canonical(text) else { return false }
    let parts = canonical.split(separator: "%")
    let v4 = IPv4Address(canonical), v6 = IPv6Address(String(parts[0]))
    guard let raw = v4?.rawValue ?? v6?.rawValue else { return false }
    if let v4 {
      guard !v4.isLoopback, !v4.isMulticast, raw[0] > 0, raw[0] < 224 else { return false }
    } else if v6?.isLoopback == true || v6?.isMulticast == true { return false }

    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return false }
    defer { freeifaddrs(first) }
    for node in sequence(first: first, next: { $0.pointee.ifa_next }) {
      let interface = node.pointee
      guard let addr = interface.ifa_addr, let mask = interface.ifa_netmask,
        interface.ifa_flags & UInt32(IFF_UP) != 0,
        interface.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { continue }
      let name = String(cString: interface.ifa_name)
      guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
      let family = Int32(addr.pointee.sa_family)
      if family == AF_INET, v4 != nil {
        func bytes(_ p: UnsafeMutablePointer<sockaddr>) -> Data {
          var a = UnsafeRawPointer(p).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
          return withUnsafeBytes(of: &a) { Data($0) }
        }
        if contains(raw, network: bytes(addr), mask: bytes(mask)) { return true }
      } else if family == AF_INET6, let v6 {
        func bytes(_ p: UnsafeMutablePointer<sockaddr>) -> Data {
          var a = UnsafeRawPointer(p).assumingMemoryBound(to: sockaddr_in6.self).pointee.sin6_addr
          return withUnsafeBytes(of: &a) { Data($0) }
        }
        var local = bytes(addr)
        if v6.isLinkLocal {
          guard UInt32(parts[1]) == if_nametoindex(name),
                IPv6Address(local)?.isLinkLocal == true else { continue }
          // Darwin may embed the interface index in bytes 2 and 3.
          local[2] = 0
          local[3] = 0
        }
        if contains(raw, network: local, mask: bytes(mask)) { return true }
      }
    }
    return false
  }
}

/// Bonjour supplies the paired iPhone's current RemotePairing port and IP.
/// Match the address of the successful PIN exchange first. Once known, the
/// opaque service instance can follow the phone to its next local IP.
final class NearbyDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
  struct Record {
    let name: String
    let addresses: [String]
    let port: UInt16
    var recognized = false
  }
  private(set) var identityKey: Data?
  private let browser = NetServiceBrowser()
  private var services = [String: NetService]()
  var changed: (() -> Void)?
  private(set) var searchFailed = false
  var state: String {
    if searchFailed { return "unavailable" }
    if services.isEmpty { return "searching" }
    guard !records.isEmpty else { return "resolving" }
    return records.contains(where: { $0.recognized }) ? "matched" : "no_match"
  }
  func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
    searchFailed = true
    changed?()
  }

  func setPairing(_ pairing: Data) {
    let plist = try? PropertyListSerialization.propertyList(from: pairing, format: nil) as? [String: Any]
    identityKey = plist?["alt_irk"] as? Data
  }
  static func recognizes(_ txt: [String: Data], key: Data?) -> Bool {
    guard let key, key.count == 16,
          let id = txt["identifier"].flatMap({ String(data: $0, encoding: .utf8) }),
          UUID(uuidString: id) != nil,
          let tag = txt["authTag"].flatMap({ String(data: $0, encoding: .utf8) }),
          tag.utf8.count == 8 else { return false }
    return key.withUnsafeBytes {
      rr_pairing_recognizes($0.bindMemory(to: UInt8.self).baseAddress, $0.count, id, tag)
    }
  }
  func start() {
    searchFailed = false
    browser.delegate = self
    browser.searchForServices(ofType: "_remotepairing._tcp.", inDomain: "local.")
  }
  func stop() {
    browser.delegate = nil
    browser.stop()
    for item in services.values { item.delegate = nil; item.stop() }
    services.removeAll()
  }
  func netServiceBrowser(_ browser: NetServiceBrowser, didFind item: NetService, moreComing: Bool) {
    guard services.count < 48, item.name.utf8.count <= 63 else { return }
    services[item.name]?.stop()
    services[item.name] = item
    item.delegate = self
    item.resolve(withTimeout: 5)
  }
  func netServiceBrowser(_ browser: NetServiceBrowser, didRemove item: NetService, moreComing: Bool) {
    services.removeValue(forKey: item.name)?.stop()
  }
  func netServiceDidResolveAddress(_ sender: NetService) { changed?() }

  private var records: [Record] {
    services.values.compactMap { item in
      guard let port = UInt16(exactly: item.port), port > 1024 else { return nil }
      let addresses = (item.addresses ?? []).compactMap { data -> String? in
        data.withUnsafeBytes { raw in
          guard let base = raw.baseAddress, raw.count >= MemoryLayout<sockaddr>.size else { return nil }
          let address = base.assumingMemoryBound(to: sockaddr.self)
          var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
          guard getnameinfo(address, socklen_t(raw.count), &buffer, socklen_t(buffer.count),
                            nil, 0, NI_NUMERICHOST) == 0 else { return nil }
          return NearbyNetwork.canonical(String(cString: buffer))
        }
      }
      let txt = item.txtRecordData().map(NetService.dictionary(fromTXTRecord:)) ?? [:]
      return Record(name: item.name, addresses: addresses, port: port,
                    recognized: Self.recognizes(txt, key: identityKey))
    }
  }

  static func resolve(_ hint: NearbyDevice?, in records: [Record],
                      permits: (String) -> Bool = NearbyNetwork.onLAN) -> NearbyDevice? {
    // Device announcements rotate. Match the pairing's authTag rather than
    // assuming a service name, user-facing device name, or IP remains stable.
    let candidates = records.filter { $0.recognized }
    let preferred = candidates.first(where: { $0.name == hint?.instance })
    for match in (preferred.map { [$0] } ?? []) + candidates {
      let choices = match.addresses.filter(permits)
      if let address = choices.first(where: { $0 == hint?.address })
        ?? choices.first(where: { IPv4Address($0) != nil }) ?? choices.first {
        return NearbyDevice(address: address, port: match.port, instance: match.name)
      }
    }
    guard let hint, permits(hint.address), hint.port > 1024 else { return nil }
    return hint
  }

  func resolve(_ hint: NearbyDevice?) -> NearbyDevice? {
    return Self.resolve(hint, in: records)
  }
}
