import CryptoKit
import Foundation
import dnssd

// Use only synthetic requests. No network, Keychain, or attached device.
let key = String(repeating: "C", count: 64)
func envelope(_ challenge: String, _ text: String) -> Data {
  let digest = SHA256.hash(data: Data("\(challenge)\n\(text)\n\(key)".utf8)).map {
    String(format: "%02x", $0)
  }.joined()
  return Data("\(challenge)\n\(digest)\n\(text)".utf8)
}
var auth = PhoneAuth(key: key)
let first = auth.challenge(at: 1)!
let text = "Café 5 × 3 📱\nNext"
let signed = envelope(first, text)
assert(auth.consume(signed + Data("!".utf8), at: 2) == nil)
assert(auth.consume(signed, at: 3) == text)
assert(auth.consume(signed, at: 4) == nil)
let old = auth.challenge(at: 2)!
assert(auth.consume(envelope(old, text), at: 40) == nil)
for _ in 0..<12 { assert(auth.challenge(at: 40) != nil) }
assert(auth.challenge(at: 41) == nil)
assert(auth.challenge(at: 80) != nil)
let good = "POST /task HTTP/1.1\r\nHost: 100.96.1.1:8421\r\nContent-Length: 120"
func valid(_ x: String) -> Bool { PhoneIO.parse(x, host: "100.96.1.1") != nil }
assert(valid(good))
assert(valid("GET /challenge HTTP/1.1\r\nHost: 100.96.1.1:8421"))
for hdr in [
  "Origin: https://example.org", "Sec-Fetch-Site: cross-site", "Transfer-Encoding: chunked",
  "Content-Length: 120", "Host: 100.96.1.1:8421",
] {
  assert(!valid(good + "\r\n" + hdr))
}
for change in [
  ("120", "99999"), ("120", "0"), ("120", "-1"), ("100.96.1.1", "127.0.0.1"), ("POST", "GET"),
  ("task", "admin"),
] {
  assert(!valid(good.replacingOccurrences(of: change.0, with: change.1)))
}
print("Phone HTTP parser and one-time challenge tests passed")

// A mobile request can be split between the header and its UTF-8 body.
// A partial post which disconnects must never reach dispatch.
func receive(_ wire: Data) -> (String, Data)? {
  var fds: [Int32] = [-1, -1]
  precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
  defer {
    close(fds[0])
    close(fds[1])
  }
  PhoneIO.timeout(fds[1], 2)
  PhoneIO.send(fds[0], wire)
  shutdown(fds[0], SHUT_WR)
  return PhoneIO.receive(fds[1], host: "100.96.1.1")
}
let nonce = auth.challenge(at: 81)!
let message = String(repeating: "a", count: 975) + " × 5"
let body = envelope(nonce, message)
let header =
  "POST /task HTTP/1.1\r\nHost: 100.96.1.1:8421\r\nX-Test: " + String(repeating: "a", count: 3600)
  + "\r\nContent-Length: \(body.count)\r\n\r\n"
let wire = Data(header.utf8) + body
assert(wire.count > 4096)
assert(receive(wire.dropLast()) == nil)
let packet = receive(wire)!
assert(packet.0 == "task")
assert(auth.consume(packet.1, at: 82) == message)
assert(auth.consume(packet.1, at: 83) == nil)
print("Partial, complete and replayed mobile posts passed")

// Audio can cease before a background iOS app sends the final hang-up.
let media = VoiceFreshness()
assert(!media.canSend(at: 10))
media.displayed(at: 10)
assert(!media.canSend(at: 10))
media.heard(at: 10.1)
assert(media.canSend(at: 10.5))
assert(!media.canSend(at: 10.8))
media.heard(at: 13.9)
assert(media.canSend(at: 13.91))
assert(!media.canSend(at: 14.01))
media.displayed(at: 14.03)
assert(!media.canSend(at: 14.02))
assert(media.canSend(at: 14.04))
print("Live touch freshness tests passed")

// Synthetic fixtures only. Old Keychain data remains readable and retains
// its media KDF identifiers when the user enables or disables Travel.
let oldRecord: [String: Any] = [
  "host": "100.65.0.1", "phone": "100.66.0.2", "peerID": "phone", "macID": "mac",
  "name": "Synthetic", "key": key, "port": 49152,
  "pairing": Data("test".utf8).base64EncodedString(),
]
let json = try JSONSerialization.data(withJSONObject: oldRecord)
var config = try JSONDecoder().decode(PhoneConfig.self, from: json)
let originalIDs = (config.macID, config.peerID)
let verified = ("100.65.0.1", "mac", "100.66.0.2", "phone")
assert(config.hasTailscale && config.verifies(verified) && config.nearby == nil)
assert(!config.verifies(("100.65.0.1", "mac", "100.66.0.2", "other")))
config.travelEnabled = false
assert(!config.hasTailscale && !config.verifies(verified))
assert(config.liveHost == "nearby" && config.livePhone == "nearby")
let listener = PhoneListener()
listener.bindVPN(config)
assert(!listener.listening)
config.travelEnabled = true
config.travelPeerID = "new-phone"
config.travelMacID = "new-mac"
assert(!config.verifies(verified))
assert(config.verifies(("100.65.0.1", "new-mac", "100.66.0.2", "new-phone")))
config.host = "nearby"
config.phone = "nearby"
config.travelEnabled = nil
config.nearby = NearbyDevice(address: "192.168.1.13", port: 49153, instance: "example")
let roundtrip = try JSONDecoder().decode(PhoneConfig.self, from: JSONEncoder().encode(config))
assert((roundtrip.macID, roundtrip.peerID) == originalIDs && roundtrip.nearby == config.nearby)
assert(!roundtrip.hasTailscale && !roundtrip.verifies(verified))
listener.bindVPN(roundtrip)
assert(!listener.listening)
assert(!PhoneConfig.isTailAddress("100.128.0.1") && !PhoneConfig.isTailAddress("10.0.0.2"))
print("Legacy route migration, stable identifiers and Wi-Fi-only HTTP isolation passed")

assert(NearbyNetwork.canonical("fe80::1") == nil)
assert(NearbyNetwork.canonical("fe80::1%2") == "fe80::1%2")
assert(NearbyNetwork.canonical("10.4.3.2") == "10.4.3.2")
assert(NearbyNetwork.canonical("fd00::2") == "fd00::2")
for invalid in ["", "example.com", "::ffff:127.0.0.1", "10.4.3.2%3", "fe80::1%0", "fd00::2%4"] {
  assert(NearbyNetwork.canonical(invalid) == nil, invalid)
}
assert(!NearbyNetwork.onLAN("127.0.0.1"))
assert(!NearbyNetwork.onLAN("::1"))
let subnet = Data([255,255,255,0]), lanID = Data([10,1,1,1])
assert(NearbyNetwork.contains(Data([10,1,1,55]), network: lanID, mask: subnet))
assert(!NearbyNetwork.contains(Data([10,1,2,55]), network: lanID, mask: subnet))
assert(!NearbyNetwork.contains(lanID, network: lanID, mask: subnet))
assert(!NearbyNetwork.contains(Data([10,1,1,55]), network: lanID, mask: Data(repeating: 0, count: 4)))
let unsigned = NearbyDiscovery.Record(name: "example", addresses: ["10.1.2.99"], port: 49152)
let rotated = NearbyDiscovery.Record(name: "new", addresses: ["10.1.2.9"], port: 49159, recognized: true)
assert(NearbyDiscovery.resolve(nil, in: [unsigned], permits: { _ in true }) == nil)
let moved = NearbyDiscovery.resolve(config.nearby, in: [unsigned, rotated], permits: { _ in true })
assert(moved?.address == "10.1.2.9" && moved?.port == 49159)
assert(NearbyDiscovery.resolve(nil, in: [rotated], permits: { _ in false }) == nil)
// Public example from idevice's PeerDevice.validate_auth_tag fixture.
let fixture = Data(base64Encoded: "Mgp6ZGPzXM2ku9br46vsiw==")!
let announcement = [
  "identifier": Data("2BE6E510-0325-4365-923E-B14C6F57DB3A".utf8),
  "authTag": Data("kXjlTr2l".utf8)
]
assert(NearbyDiscovery.recognizes(announcement, key: fixture))
assert(!NearbyDiscovery.recognizes(announcement, key: Data(repeating: 0, count: 16)))
assert(!NearbyDiscovery.recognizes(announcement, key: nil))
assert(!NearbyDiscovery.recognizes([:], key: fixture))
print("Scoped local addresses, interface boundaries and signed Bonjour recovery passed")

// Peer choice must not request a GUI during CLI tasks or automatic recovery.
let mine: PhoneCLI.Object = [
  "ID": "this-mac", "UserID": 17, "TailscaleIPs": ["100.64.2.1"]
]
func tailDevice(_ name: String, _ ip: String, owner: Int = 17, os: String = "iOS") -> PhoneCLI.Object {
  ["HostName": name, "ID": name, "UserID": owner, "OS": os, "TailscaleIPs": [ip]]
}
let tailPeers = [
  "one": tailDevice("Phone A", "100.64.2.2"),
  "two": tailDevice("Phone B", "100.64.2.3"),
  "other": tailDevice("Other user", "100.64.2.4", owner: 22),
  "invalid": tailDevice("Invalid", "192.168.4.2"),
  "wrongOS": tailDevice("Desktop", "100.64.2.5", os: "macOS"),
]
let tailStatus: PhoneCLI.Object = ["Self": mine, "Peer": tailPeers]
let savedPhone = try PhoneCLI.selectHosts(tailStatus, preferredID: "Phone B") { _ in
  fatalError("A saved Tailscale identity must not prompt")
}
assert(savedPhone.2 == "100.64.2.3" && savedPhone.3 == "Phone B")
assert((try? PhoneCLI.selectHosts(tailStatus)) == nil)
assert((try? PhoneCLI.selectHosts(tailStatus, peer: "100.64.2.4")) == nil)
let explicit = try PhoneCLI.selectHosts(tailStatus, peer: "100.64.2.2")
assert(explicit.3 == "Phone A")
let chosen = try PhoneCLI.selectHosts(tailStatus, preferredID: "unavailable") { options in
  assert(options.map(\.id) == ["Phone A", "Phone B"])
  return options[1]
}
assert(chosen.3 == "Phone B")
assert((try? PhoneCLI.selectHosts(tailStatus) { _ in
  PhoneCLI.TailPhone(id: "fake", ip: "100.64.2.8", name: "unknown")
}) == nil)
print("Saved peer, same-account picker, explicit peer and noninteractive fallback passed")

let localPhone = NearbyDevice(address: "10.1.1.8", port: 49152, instance: nil)
let onWiFi = PhoneService.Route.wifi(localPhone)
let attempts = PhoneService.routesToTry
assert(attempts(nil, false, false, false, true, localPhone) == [onWiFi])
assert(attempts(nil, false, false, true, true, localPhone) == [.travel, onWiFi])
assert(attempts(onWiFi, true, true, true, true, localPhone) == [.travel])
assert(attempts(onWiFi, true, true, true, false, localPhone).isEmpty)
assert(attempts(onWiFi, true, true, false, true, localPhone).isEmpty)
assert(attempts(.travel, true, true, true, true, localPhone).isEmpty)
assert(attempts(.travel, true, false, true, true, localPhone).isEmpty)
assert(attempts(.travel, true, true, false, true, localPhone) == [onWiFi])
assert(attempts(.travel, false, false, true, true, localPhone) == [.travel, onWiFi])
print("Wi-Fi retention, idle upgrade, active-call safety and handoff retry passed")

let registration = DevicePairing.Registration.result
assert(registration(0, DNSServiceFlags(kDNSServiceFlagsAdd)) == .advertised)
assert(registration(0, 0) == .unavailable)
assert(registration(Int32(kDNSServiceErr_NoAuth), 0) == .denied)
assert(registration(Int32(kDNSServiceErr_PolicyDenied), 0) == .denied)
assert(registration(Int32(kDNSServiceErr_ServiceNotRunning), 0) == .unavailable)
print("Bonjour registration, removal and permission error classification passed")

for label in ["Paused · 9% of weekly limit left", "Paused · 10% of weekly limit left",
              "  PAUSED  ", "Usage limit reached", "Weekly limit reached"] {
  precondition(UsageLabel.isPaused(label))
}
for label in ["", "9% of weekly limit left", "Listening", "Task paused", "Continue"] {
  precondition(!UsageLabel.isPaused(label))
}
print("Skydive quota pauses distinguished from nonblocking usage labels")

// A transport resume cannot authorize old queued touches, a solitary buffer,
// stale video, or a burst of packets that arrived all at once.
let reconnectGate = VoiceFreshness()
reconnectGate.heard(at: 10)
reconnectGate.displayed(at: 10)
let oldInput = reconnectGate.ticket(at: 10.3)!
reconnectGate.pause()
assert(!reconnectGate.canSend(at: 10.35))
reconnectGate.heard(at: 14)
assert(!reconnectGate.resume(at: 14))
reconnectGate.displayed(at: 14)
assert(!reconnectGate.canSend(at: 14))
assert(!reconnectGate.resume(at: 14.03))
reconnectGate.heard(at: 14.23)
assert(reconnectGate.resume(at: 14.25))
assert(reconnectGate.ticket(at: 14.26)! != oldInput)
reconnectGate.pause()
reconnectGate.heard(at: 15)
reconnectGate.heard(at: 15.21)
assert(!reconnectGate.resume(at: 15.22))
print("Recovery invalidates queued inputs and requires fresh audio and video")
