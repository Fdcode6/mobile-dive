import Cocoa
import CryptoKit
import Network
import Security

struct PhoneConfig: Codable {
  // macID / peerID are part of the media key schedule, even for old
  // Tailscale-only records. Never change them when enabling or disabling Travel.
  var host, phone: String
  let peerID, macID, name, key: String
  var nearby: NearbyDevice?
  var travelEnabled: Bool?
  var travelPeerID, travelMacID: String?
  let port: UInt16
  let pairing: Data
  static var folder: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Application Support/Skydive Phone")
  }
  static let account = "Skydive iPhone"
  static var lookup: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
      kSecAttrService as String: "io.github.pallavag.skydive-mac-cli.iphone",
    ]
  }
  static func read() throws -> Self {
    var q = lookup
    q[kSecReturnData as String] = true
    var result: CFTypeRef?
    let rc = SecItemCopyMatching(q as CFDictionary, &result)
    guard rc == errSecSuccess, let value = result as? Data,
      let config = try? JSONDecoder().decode(Self.self, from: value)
    else {
      throw Failure(
        rc == errSecItemNotFound
          ? "Run iphone setup to pair."
          : "Unlock the login keychain and allow Skydive iPhone access.", rc == errSecItemNotFound ? 69 : 77, "phone_pairing")
    }
    return config
  }
  func save() throws {
    var q = Self.lookup
    q[kSecValueData as String] = try JSONEncoder().encode(self)
    q[kSecAttrLabel as String] = Self.account
    let rc = SecItemAdd(q as CFDictionary, nil)
    guard rc == errSecSuccess else {
      throw Failure(
        "Could not save pairing in the Mac login keychain (status \(rc)).", 77, "keychain")
    }
  }
  func replace() throws {
    let data = try JSONEncoder().encode(self)
    let rc = SecItemUpdate(Self.lookup as CFDictionary,
                           [kSecValueData as String: data] as CFDictionary)
    guard rc == errSecSuccess else {
      throw Failure("Couldn’t update the pairing in your login keychain.", 77, "keychain")
    }
  }
  static func isTailAddress(_ text: String) -> Bool {
    guard let v4 = IPv4Address(text), v4.debugDescription == text else { return false }
    return v4.rawValue[0] == 100 && (64...127).contains(v4.rawValue[1])
  }
  var hasTailscale: Bool {
    travelEnabled != false && host != phone && Self.isTailAddress(host) && Self.isTailAddress(phone)
  }
  var liveHost: String { hasTailscale ? host : "nearby" }
  var livePhone: String { hasTailscale ? phone : "nearby" }
  func verifies(_ ids: (String, String, String, String)) -> Bool {
    hasTailscale && host == ids.0 && (travelMacID ?? macID) == ids.1 && phone == ids.2
      && (travelPeerID ?? peerID) == ids.3
  }
  func session(_ local: NearbyDevice? = nil) -> DeviceSession {
    DeviceSession(ip: local?.address ?? phone, port: local?.port ?? port, pairing: { self.pairing })
  }
}

enum PhoneCLI {
  static let help = """
    skydive-mac-cli iphone · iOS 27 and Developer Mode
      setup [--port 49152]                 Pair on the same Wi-Fi
      setup --tailscale [--peer IP]        Pair with optional Travel support
      start                                Keep the paired phone ready
      status                               Check the authenticated session
      cancel                               End the current session
      stop                                 Stop listening and disconnect
      view                                 Open the live iPhone controls
      run "task"                            Ask Skydive to use your iPhone
      shortcut                             Make a Tailscale dictation shortcut

    The Mac must stay awake and unlocked. Connect on Wi-Fi before leaving.
    """
  typealias Object = [String: Any]
  static func tailscale() throws -> Object {
    let p = Process()
    let out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/Applications/Tailscale.app/Contents/MacOS/Tailscale")
    p.arguments = ["status", "--json"]
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch {
      throw Failure("For Travel, install the standalone Mac version of Tailscale in Applications and sign in on your iPhone.", 69, "tailscale_missing")
    }
    // An unresponsive VPN helper must not block nearby control indefinitely.
    let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: timeout)
    defer { timeout.cancel() }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0,
      let r = try? JSONSerialization.jsonObject(with: data) as? Object,
      r["BackendState"] as? String == "Running"
    else { throw Failure("Connect both devices to Tailscale.", 69, "tailscale_offline") }
    return r
  }
  typealias HostIDs = (String, String, String, String)
  struct TailPhone: Equatable {
    let id: String
    let ip: String
    let name: String
  }

  /// Match account ownership before presenting choices. A peer's network
  /// identity is only a route suggestion until Apple PairVerify succeeds.
  static func selectHosts(_ r: Object, peer: String? = nil, preferredID: String? = nil,
                          choose: (([TailPhone]) throws -> TailPhone)? = nil) throws -> HostIDs {
    func ip(_ v: Object) -> String? {
      (v["TailscaleIPs"] as? [String])?.first(where: PhoneConfig.isTailAddress)
    }
    guard let me = r["Self"] as? Object, let m = ip(me),
          let mid = me["ID"] as? String, !mid.isEmpty,
          let uid = me["UserID"] as? NSNumber, uid.uint64Value > 0,
          let peers = r["Peer"] as? [String: Object]
    else { throw Failure("Check your Mac’s Tailscale account and connection.", 69, "tailscale_offline") }
    let matches = peers.values.compactMap { p -> TailPhone? in
      guard p["OS"] as? String == "iOS", p["UserID"] as? NSNumber == uid,
            let address = ip(p), address != m, peer == nil || address == peer,
            let id = p["ID"] as? String, !id.isEmpty, id != mid else { return nil }
      let raw = p["HostName"] as? String ?? ""
      let name = raw.components(separatedBy: .controlCharacters).joined()
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return TailPhone(id: id, ip: address, name: name.isEmpty ? "iPhone" : String(name.prefix(56)))
    }.sorted { ($0.name, $0.ip) < ($1.name, $1.ip) }
    guard let first = matches.first else {
      throw Failure("Connect your iPhone to Tailscale with the same account as this Mac.", 69, "phone_missing")
    }
    let selected: TailPhone
    if let preferredID, let saved = matches.first(where: { $0.id == preferredID }) {
      selected = saved
    } else if matches.count == 1 {
      selected = first
    } else if let choose {
      let choice = try choose(matches)
      guard matches.contains(choice) else { throw Failure("Choose an available iPhone.", 64, "select_peer") }
      selected = choice
    } else {
      throw Failure("Select one iPhone with --peer and its Tailscale IPv4 address.", 64, "select_peer")
    }
    return (m, mid, selected.ip, selected.id)
  }

  static func hosts(_ peer: String?) throws -> HostIDs {
    try selectHosts(tailscale(), peer: peer)
  }

  // Called from the connection worker after the person explicitly chooses
  // Enable remote access. CLI commands and automatic reconnections never prompt.
  static func travelHosts(for config: PhoneConfig, interactive: Bool) throws -> HostIDs {
    let saved = config.travelPeerID ?? (PhoneConfig.isTailAddress(config.phone) ? config.peerID : nil)
    let status = try tailscale()
    guard interactive else { return try selectHosts(status, preferredID: saved) }
    return try selectHosts(status, preferredID: saved) { choices in
      func ask() throws -> TailPhone {
        let alert = NSAlert()
        alert.messageText = "Choose your iPhone"
        alert.informativeText = "Select the iPhone you paired with Mobile Dive. Your Mac will verify it before enabling remote access."
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 325, height: 28))
        picker.addItems(withTitles: choices.map { "\($0.name)  ·  \($0.ip)" })
        alert.accessoryView = picker
        alert.addButton(withTitle: "Verify iPhone")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,
              choices.indices.contains(picker.indexOfSelectedItem) else {
          throw Failure("Remote access unchanged.", 130)
        }
        return choices[picker.indexOfSelectedItem]
      }
      if Thread.isMainThread { return try ask() }
      return try DispatchQueue.main.sync(execute: ask)
    }
  }

  static func pair(_ args: [String], companion: Bool = false) throws {
    if (try? PhoneConfig.read()) != nil {
      throw Failure("Already paired. Run iphone start.", 64, "already_paired")
    }
    var peer: String?
    var port: UInt16 = 49152
    var existing = false, travel = false, overridePort = false
    var it = args.makeIterator()
    while let arg = it.next() {
      switch arg {
      case "--tailscale": travel = true
      case "--peer":
        guard let v = it.next(), IPv4Address(v) != nil else {
          throw Failure("Expected an IPv4 address.", 64)
        }
        peer = v
      case "--port":
        guard let v = it.next(), let n = UInt16(v), n > 1024 else {
          throw Failure("Expected the RemotePairing port.", 64)
        }
        port = n
        overridePort = true
      case "--reuse-shortcut": existing = true
      case "--json": break
      default: throw Failure("Unknown option for iphone setup.", 64)
      }
    }
    travel = travel || peer != nil || existing
    let (host, mid, phone, pid) = travel
      ? try hosts(peer) : ("nearby", UUID().uuidString, "nearby", UUID().uuidString)
    var secret = SymmetricKey(size: .bits256).withUnsafeBytes {
      $0.map { String(format: "%02x", $0) }.joined()
    }
    var expected: String?
    if existing {
      let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        ".local/share/skydive-iphone-test")
      guard
        let key = try? String(
          contentsOf: base.appendingPathComponent("remote/secret"), encoding: .utf8),
        let old = try? JSONSerialization.jsonObject(
          with: Data(contentsOf: base.appendingPathComponent("remote/config.json")))
          as? [String: String],
        old["phone"] == phone, old["mac"] == host, old["peer"] == pid, old["self"] == mid,
        key.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
        let target = try? String(contentsOf: base.appendingPathComponent("target"), encoding: .utf8)
      else { throw Failure("The saved Shortcut does not match this phone.", 77) }
      secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
      expected = target.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 486, height: 328), styleMask: [.titled],
      backing: .buffered, defer: false)
    panel.title = "Mobile Dive · Pair iPhone"
    panel.appearance = NSAppearance(named: .darkAqua)
    panel.backgroundColor = NSColor(srgbRed: 0.105, green: 0.105, blue: 0.114, alpha: 1)
    panel.center()
    panel.isReleasedWhenClosed = false
    func label(_ t: String, _ y: CGFloat, _ h: CGFloat, _ size: CGFloat) -> NSTextField {
      let l = NSTextField(wrappingLabelWithString: t)
      l.font = .systemFont(ofSize: size, weight: .medium)
      l.alignment = .center
      l.frame = NSRect(x: 18, y: y, width: 450, height: h)
      panel.contentView!.addSubview(l)
      return l
    }
    _ = label("Pair your iPhone", 264, 39, 26)
    _ = label(
      "Settings → Privacy & Security → Developer Mode\nChoose Mobile Dive and enter the code below.",
      205, 52, 16)
    let digits = label("Waiting for iPhone…", 132, 60, 22)
    let hint = label("Keep both devices on the same Wi-Fi.", 86, 32, 14)
    hint.textColor = .secondaryLabelColor
    let cancel = NSButton(title: "Cancel", target: nil, action: #selector(PairingActions.stop))
    cancel.keyEquivalent = "\u{1b}"
    let retry = NSButton(title: "Retry", target: nil, action: #selector(PairingActions.again))
    let settings = NSButton(title: "Local Network Settings", target: nil, action: #selector(PairingActions.settings))
    let controls = PairingActions()
    for button in [cancel, settings, retry] {
      button.target = controls
      panel.contentView?.addSubview(button)
    }
    settings.frame = NSRect(x: 143, y: 24, width: 200, height: 34)
    retry.frame = NSRect(x: 346, y: 24, width: 105, height: 34)
    func recovery(_ visible: Bool) {
      settings.isHidden = !visible
      retry.isHidden = !visible
      cancel.frame = NSRect(x: visible ? 35 : 188, y: 24, width: 108, height: 34)
    }
    recovery(false)
    panel.sharingType = .none
    panel.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    let modal = app.beginModalSession(for: panel)
    let discovery = NearbyDiscovery()
    var displaying = true
    func closePairing() {
      guard displaying else { return }
      displaying = false
      discovery.stop()
      app.endModalSession(modal)
      panel.orderOut(nil)
    }
    defer { closePairing() }
    // This runs before NSApplication.run(). Pump AppKit events as well as
    // the default run loop so Cancel, Retry and the system privacy prompt work.
    func pump() {
      if app.runModalSession(modal) != .continue { controls.stop() }
      RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
    }
    pump()
    if controls.cancelled { throw Failure("Pairing cancelled.", 130) }
    let identity = UUID().uuidString
    func attempt() throws -> DevicePairing.Paired? {
      controls.retry = false
      recovery(false)
      hint.stringValue = "Allow Local Network access on this Mac when asked."
      digits.stringValue = "Making this Mac visible…"
      digits.font = .systemFont(ofSize: 22, weight: .semibold)
      digits.textColor = .labelColor
      discovery.start()
      let listener = try? DevicePairing(name: "Mobile Dive", host: identity)
      let began = now()
      var beganAccept = false
      var done = false
      var result: DevicePairing.Paired?
      var code: String?
      defer { if !done { listener?.cancel() } }
      while !done && now() - began < 240 {
        if controls.cancelled { throw Failure("Pairing cancelled.", 130) }
        if controls.retry && code == nil { return nil }
        let state = listener?.registration ?? .unavailable
        if let code {
          if digits.stringValue != code {
            recovery(false)
            digits.font = .monospacedDigitSystemFont(ofSize: 43, weight: .bold)
            digits.textColor = NSColor(srgbRed: 1, green: 97/255, blue: 76/255, alpha: 1)
            digits.stringValue = code
            hint.stringValue = "Enter this code on your iPhone."
          }
        } else if state == .advertised, let listener {
          recovery(false)
          digits.stringValue = "Waiting for iPhone…"
          hint.stringValue = "Keep both devices on the same Wi-Fi."
          if !beganAccept {
            beganAccept = true
            DispatchQueue.global().async {
              let value = try? listener.accept(note: { _ in }, code: { pin in
                DispatchQueue.main.async { code = pin }
              })
              DispatchQueue.main.async { result = value; done = true }
            }
          }
        } else if state != .pending || now() - began > 3 {
          recovery(true)
          digits.stringValue = state == .unavailable ? "Check your Wi-Fi" : "Allow Local Network access"
          hint.stringValue = "Allow Mobile Dive in Local Network, then choose Retry."
        }
        pump()
      }
      if controls.cancelled { throw Failure("Pairing cancelled.", 130) }
      guard let result else {
        throw Failure("Pairing timed out or was declined. Check Local Network access and try again.", 77, "pairing_failed")
      }
      return result
    }
    var result: DevicePairing.Paired?
    while result == nil {
      result = try attempt()
      if result == nil { discovery.stop() }
    }
    guard let v = result, expected == nil || v.udid.caseInsensitiveCompare(expected!) == .orderedSame else {
      throw Failure("A different iPhone responded. Check the phone and try again.", 77, "pairing_failed")
    }
    recovery(false)
    cancel.isEnabled = false
    digits.font = .systemFont(ofSize: 22, weight: .semibold)
    digits.stringValue = "Verifying your iPhone…"
    discovery.setPairing(v.pairing)
    let address = NearbyNetwork.canonical(v.address) ?? ""
    var nearby = discovery.resolve(NearbyDevice(address: address, port: port, instance: nil))
    if overridePort, let local = nearby {
      nearby = NearbyDevice(address: local.address, port: port, instance: local.instance)
    }
    guard travel || nearby != nil else {
      throw Failure("Join the same Wi-Fi and enable Local Network for Mobile Dive. Then try pairing again.", 69, "wifi_required")
    }
    let config = PhoneConfig(
      host: host, phone: phone, peerID: pid, macID: mid, name: v.name, key: secret,
      nearby: nearby, port: port, pairing: v.pairing)
    // Keep the setup panel responsive while Apple starts RemotePairing.
    let session = config.session(travel ? nil : nearby)
    var verified: Bool?
    DispatchQueue.global().async {
      for attempt in 0..<3 {
        if attempt > 0 { Thread.sleep(forTimeInterval: 0.7) }
        try? session.connect()
        if session.isOpen || session.isAnother || session.isRefused { break }
      }
      let ok = session.isOpen
      session.close()
      DispatchQueue.main.async { verified = ok }
    }
    while verified == nil { pump() }
    guard verified == true else {
      throw Failure(
        travel ? "Check Tailscale and unlock your iPhone on Wi-Fi, then try again."
               : "Couldn’t verify control. Unlock your iPhone on the same Wi-Fi, check Developer Mode and try again.",
        69, "pairing_verify")
    }
    closePairing()
    try config.save()
    if companion { return }
    if travel && !existing { try shortcut(config) }
    if !wantsJSON { print("Paired and verified over " + (travel ? "Tailscale." : "Wi-Fi.")) }
    try invoke(["start"])
  }
  static func main(_ args: [String]) throws {
    umask(0o077)
    try FileManager.default.createDirectory(
      at: PhoneConfig.folder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    switch args.first {
    case nil, "--help", "-h": print(help)
    case "setup": try pair(Array(args.dropFirst()))
    case "shortcut": try shortcut(PhoneConfig.read())
    default: try invoke(args)
    }
  }
}

private final class PairingActions: NSObject {
  var cancelled = false, retry = false
  @objc func stop() { cancelled = true }
  @objc func again() { retry = true }
  @objc func settings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
      NSWorkspace.shared.open(url)
    }
  }
}
