import CryptoKit
import Foundation
import Network
import Security

struct LiveConfig: Codable {
  let host: String
  let phone: String
  let name: String
  let secret: String

  fileprivate var key: Data? {
    guard let data = Data(base64Encoded: secret), data.count == 32 else { return nil }
    return data
  }

  // Keep old QR codes and the original TLS key schedule usable. "nearby"
  // never becomes an IP or hostname. The LAN route is discovered by Bonjour.
  var hasTailscale: Bool {
    func privateIP(_ text: String) -> Bool {
      guard let addr = IPv4Address(text), addr.debugDescription == text else { return false }
      return addr.rawValue[0] == 100 && (64...127).contains(addr.rawValue[1])
    }
    return host != phone && privateIP(host) && privateIP(phone)
  }

  var isValid: Bool {
    key != nil && (hasTailscale || (host == "nearby" && phone == "nearby"))
  }

  static let serviceType = "_mobiledive._tcp"
  var serviceName: String {
    // Opaque rendezvous label, never a user's name, hardware ID, or the PSK.
    let digest = SHA256.hash(data: Data("Mobile Dive Bonjour v1".utf8) + (key ?? Data()))
    return "md-" + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
  }

  static func routeAddress(_ endpoint: NWEndpoint) -> String? {
    guard case .hostPort(let host, _) = endpoint else { return nil }
    switch host {
    case .ipv4(let ip):
      return IPv4Address(ip.rawValue)?.debugDescription
    case .ipv6(let ip):
      if let mapped = ip.asIPv4 { return IPv4Address(mapped.rawValue)?.debugDescription }
      guard let raw = IPv6Address(ip.rawValue) else { return nil }
      if raw.isLinkLocal, let scope = ip.interface { return raw.debugDescription + "%\(scope.index)" }
      return raw.debugDescription
    default: return nil
    }
  }
}

enum LiveKind: UInt8 {
  case keyframe, video, audio, status, requestKeyframe, end, answer
  fileprivate var picture: Bool { self == .keyframe || self == .video }
  fileprivate var limit: Int {
    switch self {
    case .keyframe, .video: return 4 * 1024 * 1024
    case .audio: return 64 * 1024
    case .status, .end: return 8192
    case .answer: return LiveAnswer.maxSize
    case .requestKeyframe: return 0
    }
  }
}

struct LiveMetrics {
  var rxBytes = 0, txBytes = 0, droppedVideo = 0, droppedAudio = 0, rttMs = 0
}

// Run the inbox, listener and callbacks on one background queue. The outbox
// sits *before* dispatch so a burst from a codec cannot flood that queue.
private final class LiveOutbox {
  struct Packet {
    let kind: LiveKind
    let data: Data
    let time = ProcessInfo.processInfo.systemUptime
  }

  private let lock = NSLock()
  private var queue: [Packet] = []
  private var scheduled = false, needKey = false, askKey = false
  private var accepting = false

  func enable() {
    lock.withLock { accepting = true }
  }

  func close() {
    lock.withLock {
      accepting = false
      scheduled = false
      needKey = false
      askKey = false
      queue.removeAll()
    }
  }
  private var lost = 0
  private var bytes: Int { queue.reduce(0) { $0 + $1.data.count } }

  func push(_ kind: LiveKind, _ data: Data) -> Bool {
    lock.withLock {
      guard accepting else { return false }
      if kind.picture {
        // Never deliver deltas past a gap. One fresh IDR replaces any backlog.
        if kind == .keyframe || queue.count >= 5 || bytes + data.count > kind.limit {
          lost += queue.count
          queue.removeAll()
          needKey = kind != .keyframe
          askKey = needKey
        }
        if needKey { lost += 1 } else { queue.append(Packet(kind: kind, data: data)) }
      } else {
        // Preserve controls even when shedding queued PCM (~170 ms at 48 kHz).
        while queue.count >= 18 || (!queue.isEmpty && bytes + data.count > 16384) {
          if let i = queue.firstIndex(where: { $0.kind == .audio }) {
            queue.remove(at: i)
            lost += 1
          } else if kind == .audio {
            lost += 1
            return false
          } else {
            queue.removeFirst()
          }
        }
        queue.append(Packet(kind: kind, data: data))
      }
      if scheduled { return false }
      scheduled = true
      return true
    }
  }

  func pop() -> (Packet?, Int, Bool) {
    lock.withLock {
      let now = ProcessInfo.processInfo.systemUptime
      while let head = queue.first, now - head.time > 0.25 {
        if head.kind.picture {
          lost += queue.count
          queue.removeAll()
          needKey = true
          askKey = true
        } else if head.kind == .audio {
          queue.removeFirst()
          lost += 1
        } else {
          break
        }
      }
      defer {
        lost = 0
        askKey = false
      }
      if queue.isEmpty {
        scheduled = false
        return (nil, lost, askKey)
      }
      return (queue.removeFirst(), lost, askKey)
    }
  }
}

/// A paired phone can ask whether starting voice would work without opening
/// a viewer or routing a microphone. No device names or screen details cross.
enum VoiceReadiness: UInt8, CaseIterable {
  case unknown = 0, ready, unlockMac, closeViewer, busy, microphone, accessibility, pairing, reconnect
  case usagePaused, skydiveBusy
  static func controlUnavailable(remote: Bool) -> String {
    remote ? "Tailscale is connected, but iPhone control is offline. Keep both devices unlocked. If control stays offline, return to Wi-Fi to restore it."
           : "Unlock both devices and check that they’re on the same Wi-Fi."
  }
  func correction(remote: Bool) -> String? {
    self == .reconnect ? Self.controlUnavailable(remote: remote) : correction
  }
  var correction: String? {
    switch self {
    case .unknown, .ready: return nil
    case .usagePaused: return "Skydive paused at a usage limit. Review the Usage prompt in Skydive on your Mac before trying again."
    case .skydiveBusy: return "Skydive is already working. Finish its current task on your Mac, then try again."
    case .unlockMac: return "Unlock your Mac and keep it awake during the session."
    case .closeViewer: return "Close the iPhone viewer on your Mac first. Wait a few seconds, then try again."
    case .busy: return "Your Mac is busy. Finish the other session or setup step, then try again."
    case .microphone: return "On your Mac, open Mobile Dive and install Skydive Microphone under Voice input."
    case .accessibility: return "On your Mac, allow Mobile Dive in System Settings → Privacy & Security → Accessibility."
    case .pairing: return "iPhone control needs a new pairing. Check Developer Mode on this iPhone and pair again on your Mac."
    case .reconnect: return Self.controlUnavailable(remote: false)
    }
  }
}

final class LiveLink: @unchecked Sendable {
  var onProbe: ((Bool) -> Void)?
  var assessProbe: ((String?, @escaping (VoiceReadiness) -> Void) -> Void)?
  private(set) var readiness = VoiceReadiness.unknown
  var onRoutes: ((_ local: Bool, _ remote: Bool) -> Void)?
  static func unreachable(remote: Bool) -> String {
    remote ? "Can’t reach Mobile Dive. Check Tailscale on both devices and keep your Mac awake."
           : "Can’t reach the Mac. Open Mobile Dive on the same Wi-Fi and allow Local Network access."
  }
  private var probe = false
  var onListening: (() -> Void)?
  var onConnected: (() -> Void)?
  // A resumed call keeps its capture, viewer and native Skydive session.
  // Never replay onConnected: it owns the one-time start side effects.
  var onRecovery: ((_ connected: Bool) -> Void)?
  static let recoveryWindow = 15.0
  static let recovering = "Reconnecting…"
  static let recoveryFailed = "Couldn’t reconnect. Check both devices and start again."
  private static let resumeOffer = Data("resume-media-v1".utf8)
  private static let resumeAck = Data("resume-media-ok-v1".utf8)
  private var resumable = false
  private var recoverUntil: Double?
  private var attempt = 0
  private var generation = 0
  private var lastAttempt = 0.0
  private var clock: Double { ProcessInfo.processInfo.systemUptime }
  var onMessage: ((LiveKind, Data) -> Void)?
  var onMetrics: ((LiveMetrics) -> Void)?
  var onEnd: ((String) -> Void)?

  private final class Pipe {
    let connection: NWConnection
    var lastRx = ProcessInfo.processInfo.systemUptime
    var pings: [Data: Double] = [:]
    var authenticated = false
    var helloSent = false
    let local: Bool
    var picture = false
    init(_ c: NWConnection, local: Bool) { connection = c; self.local = local }
  }

  private let config: LiveConfig
  private let server: Bool
  private var port: NWEndpoint.Port = 8422
  private let queue = DispatchQueue(label: "skydive.live.link", qos: .userInitiated)
  private var listeners: [NWListener] = []
  private var listening = Set<ObjectIdentifier>()
  private var tryingNearby = false
  // Published exactly once, after both encrypted channels complete the same
  // handshake. The caller still verifies the independent Apple pairing key.
  private(set) var localPeer: String?
  private(set) var usingTailscale = false
  private var advertised = Set<ObjectIdentifier>()
  private var localListeners = Set<ObjectIdentifier>()
  var onAvailability: ((Bool) -> Void)?
  private var pipes = [Pipe]()
  private var timer: DispatchSourceTimer?
  private var sessionID: Data?
  private var connected = false, closing = false, closed = false
  private var metrics = LiveMetrics()
  private let control = LiveOutbox(), pictures = LiveOutbox()
  private static let suite = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!
  private static let ping: UInt8 = 254, pong: UInt8 = 255
  private var deadline = 8.0
  private var testing = false

  init(config: LiveConfig, server: Bool, probe: Bool = false) {
    self.probe = !server && probe
    self.config = config
    self.server = server
    if !server { sessionID = withUnsafeBytes(of: UUID().uuid) { Data($0) } }
  }

  #if LIVE_LINK_TEST
    var rejectResumeForTest: (() -> Bool)?
    convenience init(loopbackSecret: String, port: UInt16, server: Bool, deadline: Double = 8, probe: Bool = false) {
      self.init(
        config: LiveConfig(
          host: "127.0.0.1", phone: "127.0.0.1", name: "test", secret: loopbackSecret),
        server: server, probe: probe)
      self.port = NWEndpoint.Port(rawValue: port)!
      self.testing = true
      self.deadline = deadline
    }
  #endif

  private func parameters(_ key: Data, local: Bool) -> NWParameters {
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    let tls = NWProtocolTLS.Options()
    let options = tls.securityProtocolOptions
    let identity = Data("skydive-live-v1".utf8)
    sec_protocol_options_add_pre_shared_key(
      options, key.withUnsafeBytes { DispatchData(bytes: $0) as __DispatchData },
      identity.withUnsafeBytes { DispatchData(bytes: $0) as __DispatchData })
    sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
    sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
    sec_protocol_options_append_tls_ciphersuite(options, Self.suite)
    let parameters = NWParameters(tls: tls, tcp: tcp)
    parameters.allowLocalEndpointReuse = server
    if local {
      // LAN only. The optional VPN has a separate socket pinned to its own address.
      parameters.prohibitedInterfaceTypes = [.cellular, .other, .loopback]
      #if os(iOS)
      parameters.requiredInterfaceType = .wifi
      #endif
    } else if let address = IPv4Address(server ? config.host : config.phone) {
      parameters.requiredLocalEndpoint = .hostPort(
        host: .ipv4(address), port: server ? port : .any)
    }
    return parameters
  }

  func start() {
    queue.async { [self] in
      guard !closed, timer == nil else { return }
      guard testing || config.isValid, let key = config.key else {
        finish("Invalid Live pairing. Pair this iPhone again.")
        return
      }
      let ticker = DispatchSource.makeTimerSource(queue: queue)
      ticker.schedule(deadline: .now() + 1, repeating: 1)
      ticker.setEventHandler { [weak self] in self?.tick() }
      timer = ticker
      ticker.resume()
      if server {
        if !testing { listen(key, local: true) }
        if testing || config.hasTailscale { listen(key, local: false) }
        if listeners.isEmpty { finish("Can’t open Mobile Dive. Check Local Network access.") }
      } else if testing || config.hasTailscale {
        // Travel users can keep a connection across a Wi-Fi → mobile handoff.
        // Never fall back once the caller sent a hello, and never replay input.
        dial(key, local: false)
        if !testing {
          queue.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            _ = self?.tryLocal()
          }
        }
      } else {
        dial(key, local: true)
      }
    }
  }

  private func listen(_ key: Data, local: Bool) {
    do {
      let params = parameters(key, local: local)
      #if LIVE_BONJOUR_TEST
      let l = try NWListener(using: params, on: .any)
      #else
      let l = try NWListener(using: params, on: local ? 8423 : .any)
      #endif
      if local {
        localListeners.insert(ObjectIdentifier(l))
        l.service = NWListener.Service(name: config.serviceName, type: LiveConfig.serviceType)
        l.serviceRegistrationUpdateHandler = { [weak self, weak l] change in
          guard let self, let l, !self.closed else { return }
          let id = ObjectIdentifier(l)
          switch change {
          case .add(let ep):
            if case .service(let name, _, _, _) = ep, name == self.config.serviceName {
              self.advertised.insert(id)
            }
          case .remove: self.advertised.remove(id)
          @unknown default: return
          }
          self.availabilityChanged()
        }
      }
      l.newConnectionHandler = { [weak self] c in
        guard let self, !self.closed, !self.closing, !self.connected, self.pipes.count < 6,
          let address = LiveConfig.routeAddress(c.endpoint),
          local || address == self.config.phone
        else {
          c.cancel()
          return
        }
        #if LIVE_LINK_TEST
        if self.recoverUntil != nil && self.rejectResumeForTest?() == true {
          c.cancel()
          return
        }
        #endif
        self.open(c, local: local)
      }
      l.stateUpdateHandler = { [weak self, weak l] state in
        guard let self, let l, !self.closed else { return }
        let id = ObjectIdentifier(l)
        switch state {
        case .ready:
          self.listening.insert(id)
          self.onListening?()
        case .failed:
          self.listening.remove(id)
          self.listeners.removeAll { $0 === l }
          if self.listeners.isEmpty && !self.connected {
            self.finish("Can’t listen. Check Local Network access and try again.")
          }
        case .waiting, .cancelled: self.listening.remove(id)
        default: return
        }
        self.availabilityChanged()
      }
      listeners.append(l)
      l.start(queue: queue)
    } catch {
      // A missing optional VPN address must not tear down a working LAN listener.
    }
  }

  private func availabilityChanged() {
    // A listening socket may still be waiting for macOS Local Network approval.
    let local = listening.contains { localListeners.contains($0) && advertised.contains($0) }
    let remote = listening.contains { !localListeners.contains($0) }
    onRoutes?(local, remote)
    onAvailability?(local || remote)
  }

  private func dial(_ key: Data, local: Bool) {
    tryingNearby = local
    let destination: NWEndpoint
    if local {
      destination = .service(name: config.serviceName, type: LiveConfig.serviceType,
                             domain: "local.", interface: nil)
    } else if let ip = IPv4Address(config.host) {
      destination = .hostPort(host: .ipv4(ip), port: port)
    } else {
      finish("Invalid pairing. Scan the code on your Mac again.")
      return
    }
    for picture in (probe ? [false] : [false, true]) {
      let c = NWConnection(to: destination, using: parameters(key, local: local))
      open(c, local: local, picture: picture)
    }
  }

  private func tryLocal() -> Bool {
    guard !server, !testing, !closed, !closing, !connected, recoverUntil == nil, !tryingNearby,
          config.hasTailscale, !pipes.contains(where: { $0.helloSent }),
          let key = config.key else { return false }
    for p in pipes { p.connection.cancel() }
    pipes.removeAll()
    dial(key, local: true)
    return true
  }

  private func open(_ connection: NWConnection, local: Bool, picture: Bool = false) {
    let p = Pipe(connection, local: local)
    p.picture = picture
    pipes.append(p)
    connection.stateUpdateHandler = { [weak self, weak p] state in
      guard let self, let p, !self.closed, self.pipes.contains(where: { $0 === p }) else { return }
      switch state {
      case .ready: self.hello(p)
      case .waiting(.tls(_)):
        // An interrupted reconnect handshake also reports a TLS error. Retry
        // with the same key and pinned route, never with weaker parameters.
        if self.recoverUntil != nil || self.connected { self.disconnected(p, Self.recoveryFailed) }
        else { self.discard(p, "Pairing failed. Pair the iPhone with this Mac again.") }
      case .failed(let error):
        if case .tls = error {
          if self.recoverUntil != nil || self.connected {
            self.disconnected(p, "Live connection interrupted.")
          } else {
            self.discard(p, "Pairing failed. Check that both devices use the same pairing.")
          }
        } else {
          if self.tryLocal() { return }
          self.disconnected(p, Self.unreachable(remote: self.config.hasTailscale))
        }
      case .cancelled: self.disconnected(p, "Connection closed.")
      default: break
      }
    }
    connection.start(queue: queue)
  }

  private func answerProbe(_ p: Pipe) {
    let respond: (VoiceReadiness) -> Void = { [weak self, weak p] state in
      guard let self, let p else { return }
      self.queue.async { [weak self, weak p] in
        guard let self, let p, !self.closed, !self.closing, self.pipes.contains(where: { $0 === p }) else { return }
        // Build 2 reads only the 2 echo. New clients can also read a reason.
        p.connection.send(content: Data([2, state.rawValue]), completion: .contentProcessed {
          [weak owner = self, weak pipe = p] _ in
          guard let owner, let pipe else { return }
          owner.discard(pipe)
        })
      }
    }
    if let assessProbe {
      assessProbe(p.local ? LiveConfig.routeAddress(p.connection.endpoint) : nil, respond)
    } else {
      respond(.unknown)
    }
  }

  private func readReadiness(_ p: Pipe) {
    p.connection.receive(minimumIncompleteLength: 1, maximumLength: 1) {
      [weak self, weak p] data, _, _, _ in
      guard let self, let p, !self.closed, self.pipes.contains(where: { $0 === p }) else { return }
      // A build 2 companion closes after its authenticated one-byte echo.
      self.readiness = data?.first.flatMap(VoiceReadiness.init(rawValue:)) ?? .unknown
      self.onProbe?(!p.local && !self.testing)
      self.finish("Checked")
    }
  }

  // A fresh shared session ID binds both authenticated channels to this call.
  private func hello(_ p: Pipe) {
    guard
      let m = p.connection.metadata(definition: NWProtocolTLS.definition)
        as? NWProtocolTLS.Metadata,
      sec_protocol_metadata_get_negotiated_tls_ciphersuite(m.securityProtocolMetadata) == Self.suite
    else {
      discard(p, "Live authentication failed.")
      return
    }
    if !server {
      p.helloSent = true
      let tag: UInt8 = (recoverUntil == nil ? 0 : 3) + (p.picture ? 1 : 0)
      p.connection.send(content: Data([probe ? 2 : tag]) + sessionID!, completion: .idempotent)
    }
    read(p, count: server ? 17 : 1) { link, pipe, data in
      // A reachability check is one authenticated connection with no media
      // channels. It cannot create a viewer, route a mic or trigger an action.
      if data.first == 2, link.server, link.recoverUntil == nil {
        link.answerProbe(pipe)
        return
      }
      if link.probe {
        if data.first == 2 {
          link.readReadiness(pipe)
        } else { link.discard(pipe, "Update Mobile Dive on your Mac.") }
        return
      }
      // Resume-only tags cannot create a call on a fresh listener. Pin both
      // pipes to the original authenticated session and verified route.
      let resuming = link.recoverUntil != nil
      let base: UInt8 = resuming ? 3 : 0
      guard let tag = data.first, tag == base || tag == base + 1 else {
        link.discard(pipe)
        return
      }
      let byte = tag - base
      if link.server {
        let id = Data(data.dropFirst())
        if resuming {
          guard link.sessionID == id, pipe.local == link.tryingNearby,
                !pipe.local || LiveConfig.routeAddress(pipe.connection.endpoint) == link.localPeer
          else { link.discard(pipe); return }
        }
        guard link.sessionID == nil || link.sessionID == id,
          !link.pipes.contains(where: { $0.authenticated &&
            ($0.picture == (byte == 1) || $0.local != pipe.local) })
        else {
          link.discard(pipe)
          return
        }
        link.sessionID = id
        pipe.picture = byte == 1
      } else if (byte == 1) != pipe.picture {
        link.discard(pipe)
        return
      }
      pipe.authenticated = true
      let active = link.pipes.filter { $0.authenticated }
      guard active.count == 2 else { return }
      if !resuming {
        link.tryingNearby = pipe.local
        link.usingTailscale = !pipe.local && !link.testing
      }
      if link.server, pipe.local, !resuming {
        link.localPeer = LiveConfig.routeAddress(pipe.connection.endpoint)
      }
      if let until = link.recoverUntil, link.clock >= until {
        link.finish(Self.recoveryFailed)
        return
      }
      link.recoverUntil = nil
      link.connected = true
      link.control.enable()
      link.pictures.enable()
      for extra in link.pipes where !extra.authenticated { link.discard(extra) }
      for member in active {
        if link.server {
          member.connection.send(content: Data([base + (member.picture ? 1 : 0)]), completion: .idempotent)
        }
        member.lastRx = ProcessInfo.processInfo.systemUptime
        link.header(member)
      }
      if resuming {
        link.onRecovery?(true)
        if !link.server { link.onMessage?(.requestKeyframe, Data()) }
      } else {
        if !link.server && link.onRecovery != nil {
          link.send(.status, Self.resumeOffer)
        }
        link.onConnected?()
      }
    }
  }

  private func read(_ p: Pipe, count: Int, _ body: @escaping (LiveLink, Pipe, Data) -> Void) {
    p.connection.receive(minimumIncompleteLength: count, maximumLength: count) {
      [weak self, weak p] data, _, _, error in
      guard let self, let p, !self.closed, self.pipes.contains(where: { $0 === p }) else { return }
      guard error == nil, let data, data.count == count else {
        self.disconnected(p, "Live connection closed.")
        return
      }
      body(self, p, data)
    }
  }

  private static func packet(_ type: UInt8, _ data: Data) -> Data {
    let n = data.count
    var result = Data(capacity: n + 4)
    result.append(contentsOf: [
      type, UInt8(n >> 16), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n),
    ])
    result.append(data)
    return result
  }

  private func header(_ p: Pipe) {
    read(p, count: 4) { link, pipe, header in
      let type = header.first!
      let n = header.dropFirst().reduce(0) { ($0 << 8) | Int($1) }
      if type == Self.ping || type == Self.pong {
        guard n == 8 else {
          link.discard(pipe)
          return
        }
      } else {
        guard let kind = LiveKind(rawValue: type), kind.picture == pipe.picture,
          n <= kind.limit, n > 0 || !kind.picture
        else {
          link.discard(pipe)
          return
        }
      }
      if n == 0 {
        link.receive(pipe, type, Data())
      } else {
        link.read(pipe, count: n) { $0.receive($1, type, $2) }
      }
    }
  }

  private func receive(_ p: Pipe, _ type: UInt8, _ data: Data) {
    p.lastRx = ProcessInfo.processInfo.systemUptime
    if type == Self.ping {
      p.connection.send(content: Self.packet(Self.pong, data), completion: .idempotent)
    } else if type == Self.pong {
      if !p.picture, let sent = p.pings.removeValue(forKey: data) {
        metrics.rttMs = Int(max(0, p.lastRx - sent) * 1_000)
      }
    } else if let kind = LiveKind(rawValue: type) {
      if kind == .end {
        finish("Session ended.")
        return
      }
      if kind == .status && data == Self.resumeOffer && server {
        if onRecovery != nil {
          resumable = true
          send(.status, Self.resumeAck)
        }
      } else if kind == .status && data == Self.resumeAck && !server {
        resumable = onRecovery != nil
      } else if !closing {
        metrics.rxBytes += data.count
        onMessage?(kind, data)
      }
    }
    if !closed { header(p) }
  }

  func send(_ kind: LiveKind, _ data: Data) {
    if kind == .end {
      stop()
      return
    }
    guard data.count <= kind.limit, !kind.picture || !data.isEmpty else { return }
    let box = kind.picture ? pictures : control
    if box.push(kind, data) {
      queue.async { [weak self] in self?.pump(kind.picture) }
    }
  }

  private func pump(_ picture: Bool) {
    let (next, lost, newKey) = (picture ? pictures : control).pop()
    if !connected || closed || closing { return }
    if picture { metrics.droppedVideo += lost } else { metrics.droppedAudio += lost }
    if newKey { onMessage?(.requestKeyframe, Data()) }
    guard let next, let p = pipes.first(where: { $0.picture == picture }) else { return }
    let payload = Self.packet(next.kind.rawValue, next.data)
    metrics.txBytes += next.data.count
    p.connection.send(
      content: payload,
      completion: .contentProcessed { [weak self, weak p] error in
        guard let self, let p, self.pipes.contains(where: { $0 === p }) else { return }
        if error != nil {
          self.disconnected(p, "Live connection interrupted.")
        } else {
          self.pump(picture)
        }
      })
  }

  /// Both peers opt in over the authenticated control channel. Reconnection
  /// replaces both TCP streams, discarding any backlog from the original lane.
  func reconnect() {
    queue.async { [weak self] in
      guard let self, self.connected else { return }
      if self.resumable { self.beginRecovery() }
      else { self.finish("Phone stream interrupted. Start again.") }
    }
  }

  private func disconnected(_ p: Pipe, _ reason: String) {
    guard !closed, pipes.contains(where: { $0 === p }) else { return }
    if !closing && resumable && connected {
      beginRecovery()
    } else if !server && !closing && recoverUntil != nil {
      retryClient()
    } else {
      discard(p, reason)
    }
  }

  private func resetPipes() {
    generation += 1
    let old = pipes
    pipes.removeAll()
    for p in old { p.connection.forceCancel() }
  }

  private func beginRecovery() {
    guard connected, !closing, !closed else { return }
    recoverUntil = clock + Self.recoveryWindow
    connected = false
    control.close()
    pictures.close()
    metrics = LiveMetrics()
    onRecovery?(false)
    attempt = 0
    if server { resetPipes() } else { retryClient() }
  }

  private func retryClient() {
    resetPipes()
    let ticket = generation
    let delay = min(1.5, 0.25 * Double(attempt + 1))
    attempt += 1
    queue.asyncAfter(deadline: .now() + delay) { [weak self] in
      guard let self, !self.closed, !self.closing, self.generation == ticket,
            let until = self.recoverUntil, let key = self.config.key else { return }
      guard self.clock < until else { self.finish(Self.recoveryFailed); return }
      self.lastAttempt = self.clock
      self.dial(key, local: self.tryingNearby)
    }
  }

  private func tick() {
    let now = clock
    if let until = recoverUntil {
      if now >= until { finish(Self.recoveryFailed); return }
      if server {
        for p in pipes where now - p.lastRx > 2.5 { discard(p) }
      } else if !pipes.isEmpty && now - lastAttempt > 2.5 {
        retryClient()
      }
      return
    }
    for p in pipes {
      if now - p.lastRx > (resumable && connected ? min(deadline, 3.5) : deadline) {
        disconnected(
          p,
          connected
            ? "Live connection timed out. Start again when both devices are online."
            : Self.unreachable(remote: config.hasTailscale))
      } else if connected {
        // Only echo an opaque nonce. Device uptime stays on the local device.
        let nonce = withUnsafeBytes(of: UInt64.random(in: .min ... .max)) { Data($0) }
        if !p.picture {
          p.pings = p.pings.filter { now - $0.value < deadline }
          p.pings[nonce] = now
        }
        p.connection.send(content: Self.packet(Self.ping, nonce), completion: .idempotent)
      }
    }
    if connected {
      onMetrics?(metrics)
      metrics = LiveMetrics()
    }
  }

  private func discard(_ p: Pipe, _ reason: String = "Invalid Live session.") {
    if closed { return }
    if !server || (connected && p.authenticated) {
      finish(reason)
    } else {
      pipes.removeAll { $0 === p }
      p.connection.cancel()
      if !connected && p.authenticated && recoverUntil == nil { sessionID = nil }
    }
  }

  func stop() {
    queue.async { [self] in
      if closing || closed { return }
      closing = true
      guard connected, let p = pipes.first(where: { !$0.picture }) else {
        finish("Session ended.")
        return
      }
      control.close()
      pictures.close()
      timer?.cancel()
      for listener in listeners { listener.cancel() }
      // Let the peer see a deliberate hang-up on the control lane before
      // either socket is cancelled. Never block shutdown on a missing peer.
      p.connection.send(
        content: Self.packet(LiveKind.end.rawValue, Data()), completion: .idempotent)
      queue.asyncAfter(deadline: .now() + 0.25) { [self] in finish("Session ended.") }
    }
  }

  private func finish(_ reason: String) {
    guard !closed else { return }
    closed = true
    connected = false
    control.close()
    pictures.close()
    timer?.cancel()
    for listener in listeners { listener.cancel() }
    for p in pipes { p.connection.cancel() }
    pipes.removeAll()
    onEnd?(closing ? "Session ended." : reason)
  }
}

/// Only authenticated, explicit answers. The text is never executed or parsed as a command.
enum LiveAnswer {
  static let maxSize = 36 + 4096
  static let support = Data("answers-v2".utf8)
  static func pack(_ message: String, id: UUID) -> Data {
    Data((id.uuidString + message).utf8)
  }
  static func receipt(_ id: UUID) -> Data { Data(("received:" + id.uuidString).utf8) }
  static func acknowledged(_ data: Data) -> UUID? {
    guard data.count == 45, data.starts(with: "received:".utf8) else { return nil }
    return UUID(uuidString: String(decoding: data.dropFirst(9), as: UTF8.self))
  }
  static func decode(_ data: Data) -> (UUID, String)? {
    guard data.count > 36, data.count <= maxSize,
      let id = UUID(uuidString: String(decoding: data.prefix(36), as: UTF8.self)),
      let raw = String(data: data.dropFirst(36), encoding: .utf8) else { return nil }
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.unicodeScalars.allSatisfy({
      $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0)
    }) else { return nil }
    return (id, text)
  }
}
