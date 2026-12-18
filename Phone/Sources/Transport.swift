import CryptoKit
import Darwin
import Foundation

// The iPhone sends a new challenge and a keyed digest for every request.
// Preserve the exact UTF-8 bytes (including dictation punctuation). No command
// text, pairing material, challenge, or reply is written to the event log.
struct PhoneAuth {
  var challenges: [String: Double] = [:]
  let key: String
  mutating func challenge(at: Double) -> String? {
    challenges = challenges.filter { $0.value > at }
    guard challenges.count < 12 else { return nil }
    let nonce = SymmetricKey(size: .bits192).withUnsafeBytes {
      $0.map { String(format: "%02x", $0) }.joined()
    }
    challenges[nonce] = at + 35
    return nonce
  }
  mutating func consume(_ data: Data, at: Double) -> String? {
    let parts = data.split(separator: 10, maxSplits: 2, omittingEmptySubsequences: false)
    guard parts.count == 3, let nonce = String(data: parts[0], encoding: .utf8),
      nonce.utf8.count == 48,
      let expiry = challenges[nonce], expiry > at, parts[1].count == 64,
      let task = String(data: parts[2], encoding: .utf8), task.count <= 1000, !task.contains("\0"),
      !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    let expected = SHA256.hash(
      data: Data(parts[0]) + Data([10]) + parts[2] + Data([10]) + Data(key.utf8)
    )
    .map { String(format: "%02x", $0) }.joined()
    guard zip(parts[1], expected.utf8).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else {
      return nil
    }
    challenges.removeValue(forKey: nonce)
    return task
  }
}

enum PhoneIO {
  typealias Object = [String: Any]
  static var endpoint: String { PhoneConfig.folder.appendingPathComponent("control.sock").path }
  static func local(_ fd: Int32, bindSocket: Bool) -> Bool {
    var a = sockaddr_un()
    a.sun_family = sa_family_t(AF_UNIX)
    let size = MemoryLayout<sockaddr_un>.size
    guard endpoint.utf8.count < MemoryLayout.size(ofValue: a.sun_path) else { return false }
    a.sun_len = UInt8(size)
    withUnsafeMutableBytes(of: &a.sun_path) {
      $0.copyBytes(from: Array(endpoint.utf8) + [UInt8(0)])
    }
    return withUnsafePointer(to: &a) { p in
      p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        (bindSocket
          ? Darwin.bind(fd, $0, socklen_t(size)) : Darwin.connect(fd, $0, socklen_t(size))) == 0
      }
    }
  }
  static func timeout(_ fd: Int32, _ seconds: Int = 7) {
    var tv = timeval(tv_sec: seconds, tv_usec: 0)
    for opt in [SO_RCVTIMEO, SO_SNDTIMEO] {
      setsockopt(fd, SOL_SOCKET, opt, &tv, socklen_t(MemoryLayout.size(ofValue: tv)))
    }
  }
  static func send(_ fd: Int32, _ data: Data) {
    data.withUnsafeBytes { buf in
      guard let base = buf.baseAddress else { return }
      var sent = 0
      while sent < buf.count {
        let n = Darwin.send(fd, base + sent, buf.count - sent, 0)
        if n <= 0 { return }
        sent += n
      }
    }
  }
  static func line(_ fd: Int32, _ limit: Int) -> Object? {
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while data.count < limit {
      let n = recv(fd, &buf, buf.count, 0)
      if n <= 0 { return nil }
      data.append(contentsOf: buf.prefix(n))
      if data.last == 10 { return try? JSONSerialization.jsonObject(with: data) as? Object }
    }
    return nil
  }
  static func json(_ fd: Int32, _ object: Object) {
    if var d = try? JSONSerialization.data(withJSONObject: object) {
      d.append(10)
      send(fd, d)
    }
    close(fd)
  }
  static func call(_ op: String, _ task: String = "") -> Object? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    timeout(fd, op == "run" ? 240 : 5)
    guard local(fd, bindSocket: false),
      var d = try? JSONSerialization.data(withJSONObject: ["command": op, "task": task])
    else { return nil }
    d.append(10)
    send(fd, d)
    return line(fd, 160000)
  }
  static func http(_ fd: Int32, _ code: Int, _ text: String) {
    let data = Data(text.utf8)
    let h =
      "HTTP/1.1 \(code) \(code<300 ? "OK":"Rejected")\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
    send(fd, Data(h.utf8) + data)
    close(fd)
  }
  static func parse(_ header: String, host: String) -> (String, Int)? {
    var lines = header.components(separatedBy: "\r\n")
    let request = lines.removeFirst().components(separatedBy: " ")
    guard request.count == 3, request[2] == "HTTP/1.1" else { return nil }
    var fields = [String: String]()
    for line in lines {
      guard let i = line.firstIndex(of: ":") else { return nil }
      let name = String(line[..<i]).lowercased()
      guard !name.isEmpty, !name.contains(" "), !name.contains("\t"), fields[name] == nil else {
        return nil
      }
      fields[name] = String(line[line.index(after: i)...]).trimmingCharacters(in: .whitespaces)
    }
    guard fields["host"] == host + ":8421", fields["origin"] == nil,
      fields["sec-fetch-site"] == nil, fields["transfer-encoding"] == nil
    else { return nil }
    if request[0] == "GET", request[1] == "/challenge", (fields["content-length"] ?? "0") == "0" {
      return ("challenge", 0)
    }
    if request[0] == "POST", request[1] == "/task", let raw = fields["content-length"],
      let n = Int(raw), (115...4608).contains(n)
    {
      return ("task", n)
    }
    return nil
  }
  static func receive(_ fd: Int32, host: String) -> (String, Data)? {
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    let deadline = now() + 7
    while data.count < 13000 && now() < deadline {
      let n = recv(fd, &buf, buf.count, 0)
      if n <= 0 { return nil }
      data.append(contentsOf: buf.prefix(n))
      guard let range = data.range(of: Data([13, 10, 13, 10])) else {
        if data.count > 8192 { return nil }
        continue
      }
      guard range.lowerBound <= 8192,
        let h = String(data: data[..<range.lowerBound], encoding: .utf8),
        let (op, size) = parse(h, host: host)
      else { return nil }
      if data.count - range.upperBound == size { return (op, Data(data[range.upperBound...])) }
      if data.count - range.upperBound > size { return nil }
    }
    return nil
  }
}

final class PhoneListener {
  private var control: DispatchSourceRead?
  private var vpn: DispatchSourceRead?
  private var identity: UUID?
  var listening: Bool { vpn != nil }
  private let capacity = DispatchSemaphore(value: 8)
  var local: ((Int32, PhoneIO.Object) -> Void)?
  var remote: ((Int32, String, Data) -> Void)?
  var diagnostic: ((String) -> Void)?
  func begin() throws {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    unlink(PhoneIO.endpoint)
    guard fd >= 0, PhoneIO.local(fd, bindSocket: true), listen(fd, 8) == 0 else {
      close(fd)
      throw Failure("Cannot create iPhone control socket.", 69)
    }
    control = acceptClients(fd, nil, nil)
  }

  // The legacy Shortcut posts plaintext inside an authenticated VPN only.
  // Never bind TCP 8421 for LAN, and invalidate in-flight HTTP when disabled.
  func bindVPN(_ config: PhoneConfig?) {
    guard let config, config.hasTailscale else {
      identity = nil
      vpn?.cancel()
      vpn = nil
      return
    }
    guard !listening else { return }
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_port = UInt16(8421).bigEndian
    guard inet_pton(AF_INET, config.host, &addr.sin_addr) == 1, addr.sin_addr.s_addr != 0 else {
      return
    }
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return }
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, 4)
    let ok = withUnsafePointer(to: &addr) { p in
      p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
      }
    }
    guard ok, listen(fd, 8) == 0 else {
      close(fd)
      return
    }
    let token = UUID()
    identity = token
    vpn = acceptClients(fd, config, token)
  }
  private func acceptClients(_ fd: Int32, _ config: PhoneConfig?, _ token: UUID?) -> DispatchSourceRead {
    _ = fcntl(fd, F_SETFL, O_NONBLOCK)
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    let src = DispatchSource.makeReadSource(
      fileDescriptor: fd, queue: DispatchQueue.global(qos: .userInitiated))
    src.setCancelHandler { close(fd) }
    src.setEventHandler { [weak self] in
      guard let self else { return }
      var addr = sockaddr_storage()
      var size = socklen_t(MemoryLayout<sockaddr_storage>.size)
      let client = withUnsafeMutablePointer(to: &addr) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(fd, $0, &size) }
      }
      guard client >= 0 else { return }
      _ = fcntl(client, F_SETFL, 0)
      _ = fcntl(client, F_SETFD, FD_CLOEXEC)
      if let config {
        var expected = in_addr()
        let source = withUnsafePointer(to: &addr) { p in
          p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
        }
        guard inet_pton(AF_INET, config.phone, &expected) == 1, source == expected.s_addr
        else {
          close(client)
          return
        }
      } else {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == geteuid() else {
          close(client)
          return
        }
      }
      guard self.capacity.wait(timeout: .now()) == .success else {
        close(client)
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        defer { self.capacity.signal() }
        if config != nil { self.diagnostic?("Paired phone opened connection") }
        PhoneIO.timeout(client)
        if let config, let (op, data) = PhoneIO.receive(client, host: config.host) {
          DispatchQueue.main.async {
            guard self.identity == token else { close(client); return }
            self.remote?(client, op, data)
          }
        } else if config == nil, let obj = PhoneIO.line(client, 8192) {
          DispatchQueue.main.async { self.local?(client, obj) }
        } else {
          if config != nil { self.diagnostic?("Phone connection ended without a complete valid request") }
          close(client)
        }
      }
    }
    src.resume()
    return src
  }
}
