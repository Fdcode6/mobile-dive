import Foundation
import Network

func require(_ result: Bool, _ message: String) {
  if result { return }
  print("FAIL", message)
  exit(1)
}

func wait(_ semaphore: DispatchSemaphore, _ description: String, _ seconds: Double = 4) {
  require(semaphore.wait(timeout: .now() + seconds) == .success, description)
}

let key = Data((0..<32).map { UInt8($0) }).base64EncodedString()
let wrong = Data(repeating: 1, count: 32).base64EncodedString()
func config(_ a: String, _ b: String, _ secret: String = key) -> LiveConfig {
  LiveConfig(host: a, phone: b, name: "Mac", secret: secret)
}
let existing = config("100.64.1.2", "100.127.0.5")
let nearby = config("nearby", "nearby")
require(existing.isValid && existing.hasTailscale, "accept CGNAT IPv4")
require(nearby.isValid && !nearby.hasTailscale, "nearby without Tailscale")
require(nearby.serviceName == existing.serviceName, "migration keeps rendezvous")
require(nearby.serviceName != config("nearby", "nearby", wrong).serviceName, "distinct rendezvous")
require(!nearby.serviceName.contains(key), "secret absent from Bonjour")
require(!config("nearby", "nearby", "short").isValid, "reject bad LAN key")
require(LiveConfig.routeAddress(.hostPort(host: "192.168.0.24", port: 8423)) == "192.168.0.24", "local IPv4")
require(LiveConfig.routeAddress(.hostPort(host: "::ffff:192.168.0.24", port: 8423)) == "192.168.0.24", "mapped IPv4")
require(LiveConfig.routeAddress(.hostPort(host: "fd61::1", port: 8423)) == "fd61::1", "local IPv6")
require(LiveConfig.routeAddress(.hostPort(host: "mac.local", port: 8423)) == nil, "no DNS names")
for (a, b) in [
  ("nearby", "100.65.0.1"), ("100.65.0.1", "nearby"), ("192.168.0.1", "192.168.0.2"),
  ("100.63.1.1", "100.64.1.1"), ("0.0.0.0", "100.65.0.8"), ("127.0.0.1", "127.0.0.1"),
  ("100.64.1.2", "100.64.1.2"), ("100.64.1.2", "100.128.1.2"), ("100.64.0.1", "example.com"),
] {
  require(!config(a, b).isValid, "reject non-tailnet addresses")
}
require(!config("100.64.1.2", "100.64.1.3", "short").isValid, "reject bad keys")
let port = UInt16.random(in: 51000...62000)
let server = LiveLink(loopbackSecret: key, port: port, server: true)
let client = LiveLink(loopbackSecret: key, port: port, server: false)
let denied = LiveLink(loopbackSecret: wrong, port: port, server: false, deadline: 2.5)
let ready = DispatchSemaphore(value: 0)
let started = DispatchSemaphore(value: 0)
let stopped = DispatchSemaphore(value: 0)
let transmitted = DispatchSemaphore(value: 0)
let rejected = DispatchSemaphore(value: 0)
let metric = DispatchSemaphore(value: 0)
let request = DispatchSemaphore(value: 0)
let media = Data((0..<640).map { UInt8(truncatingIfNeeded: $0) })
let picture = Data(repeating: 0xC0, count: 1_000_001)
let status = Data("Paired 📱".utf8)
let id = UUID()
let message = LiveAnswer.pack("Found 3 photos. 📸", id: id)
require(LiveAnswer.decode(message)?.1 == "Found 3 photos. 📸", "UTF-8 reply")
require(LiveAnswer.decode(LiveAnswer.pack("  ", id: id)) == nil, "blank reply")
require(LiveAnswer.decode(LiveAnswer.pack("x\0y", id: id)) == nil, "invalid control")
require(LiveAnswer.decode(LiveAnswer.pack(String(repeating: "é", count: 2049), id: id)) == nil, "reply cap")
require(LiveAnswer.acknowledged(LiveAnswer.receipt(id)) == id, "reply receipt")
require(LiveAnswer.acknowledged(status) == nil, "bad receipt")
let receipt = DispatchSemaphore(value: 0)
var approved = false
server.onListening = { ready.signal() }
server.onConnected = {
  require(approved, "reject client with wrong secret")
  started.signal()
}
client.onConnected = { started.signal() }
server.onEnd = {
  require($0 == "Session ended.", "graceful server end: \($0)")
  stopped.signal()
}
client.onEnd = {
  require($0 == "Session ended.", "graceful client end")
  stopped.signal()
}
server.onMessage = { k, d in
  switch k {
  case .status:
    require(LiveAnswer.acknowledged(d) == id, "receipt belongs to sent answer")
    receipt.signal()
    return
  case .audio: require(d == media, "audio roundtrip")
  case .keyframe: require(d == picture, "multiframe payload")
  default: require(false, "server unexpected input \(k)")
  }
  transmitted.signal()
}
server.onMetrics = { m in
  if m.rxBytes > 0 { print("received", m.rxBytes, "bytes") }
  metric.signal()
}
client.onMessage = { k, d in
  switch k {
  case .answer:
    require(d == message, "answer")
    client.send(.status, LiveAnswer.receipt(id))
    transmitted.signal()
  case .status:
    require(d == status, "status")
    transmitted.signal()
  case .requestKeyframe:
    require(d.isEmpty, "zero length keyframe request")
    request.signal()
  default: require(false, "client unexpected input \(k)")
  }
}
denied.onEnd = {
  print("wrong key test", $0)
  rejected.signal()
}
denied.onConnected = { require(false, "wrong key accepted") }
server.start()
wait(ready, "listener")
denied.start()
wait(rejected, "wrong key", 10)
require(VoiceReadiness.reconnect.correction(remote: true)?.contains("Tailscale") == true,
        "remote pairing is distinct from same-Wi-Fi setup")
require(VoiceReadiness.reconnect.correction(remote: false)?.contains("same Wi-Fi") == true,
        "local setup guidance")
require(VoiceReadiness.usagePaused.correction(remote: true) == VoiceReadiness.usagePaused.correction,
        "do not retry or obscure usage pauses")
for expected in VoiceReadiness.allCases {
  let probe = LiveLink(loopbackSecret: key, port: port, server: false, probe: true)
  let checked = DispatchSemaphore(value: 0)
  server.assessProbe = { peer, respond in
    require(peer == nil, "loopback must not supply a LAN address")
    respond(expected)
  }
  probe.onProbe = { [weak probe] _ in
    require(probe?.readiness == expected, "wrong readiness")
    require((expected.correction == nil) == (expected == .unknown || expected == .ready),
            "blocking readiness requires a correction")
    checked.signal()
  }
  probe.onConnected = { require(false, "probe must not open voice") }
  probe.start()
  wait(checked, "authenticated connection test")
  require(started.wait(timeout: .now() + 0.02) == .timedOut, "probe activated the server")
}
print("All \(VoiceReadiness.allCases.count) preflight states passed without media")
approved = true
client.send(.status, Data("ignored before start".utf8))
client.start()
wait(started, "client connected")
wait(started, "server connected")
print("handshake succeeded")
client.send(.audio, media)
client.send(.keyframe, picture)
server.send(.status, status)
server.send(.answer, Data(repeating: 1, count: LiveAnswer.maxSize + 1))
server.send(.answer, message)
server.send(.requestKeyframe, Data())
for i in 1...4 { wait(transmitted, "media exchange \(i)") }
wait(request, "keyframe")
wait(receipt, "iPhone acknowledged answer")
wait(metric, "metrics")
wait(metric, "heartbeat")
client.stop()
client.stop()
wait(stopped, "client stopped")
wait(stopped, "server stopped")
print("passed")

func overloadAndTimeout() {
  let port = UInt16.random(in: 51000...62000)
  let a = LiveLink(loopbackSecret: key, port: port, server: true, deadline: 1.5)
  let b = LiveLink(loopbackSecret: key, port: port, server: false)
  let listening = DispatchSemaphore(value: 0)
  let timedOut = DispatchSemaphore(value: 0)
  let keyNeeded = DispatchSemaphore(value: 0)
  let statusSeen = DispatchSemaphore(value: 0)
  let gotMetrics = DispatchSemaphore(value: 0)
  let unstick = DispatchSemaphore(value: 0)
  let blocked = DispatchSemaphore(value: 0)
  let closed = DispatchSemaphore(value: 0)
  var audioCount = 0
  a.onListening = { listening.signal() }
  b.onConnected = {
    // Block the same queue which drains the outbox and fill it from a burst.
    for _ in 0..<40 {
      b.send(.audio, Data(repeating: 42, count: 1920))
      b.send(.video, media)
    }
    b.send(.audio, Data(repeating: 42, count: 65537))
    b.send(.status, status)
  }
  a.onMessage = { k, d in
    if k == .audio {
      audioCount += 1
      require(d.count == 1920 && audioCount <= 8, "audio queue bounded")
    } else if k == .status {
      require(d == status && audioCount > 0, "control preserved after shedding PCM")
      statusSeen.signal()
    } else {
      require(false, "released a broken video chain")
    }
  }
  b.onMessage = { k, d in
    if k == .requestKeyframe {
      keyNeeded.signal()
    } else if k == .status {
      blocked.signal()
      wait(unstick, "test receiver unblocked", 6)
    }
  }
  b.onMetrics = { m in
    if m.droppedVideo == 40 && m.droppedAudio == 32 { gotMetrics.signal() }
  }
  a.onEnd = { reason in
    require(reason.contains("timed out"), "independent liveness timer: " + reason)
    timedOut.signal()
  }
  b.onEnd = { _ in closed.signal() }
  a.start()
  wait(listening, "fresh listener")
  b.start()
  wait(statusSeen, "bounded audio queue with control delivery")
  wait(keyNeeded, "new keyframe requested locally")
  wait(gotMetrics, "drop metrics")
  a.send(.status, status)
  wait(blocked, "peer artificially stalled")
  wait(timedOut, "timing out stalled peer")
  unstick.signal()
  wait(closed, "timeout propagation")
  print("bounded overload, keyframe recovery request and idle timeout passed")
}
overloadAndTimeout()

// Exercise real NWConnection failures. Keep one call ID through multiple
// fresh TLS pairs. A second client with the same key cannot take over.
func testRecovery() {
  let port = UInt16.random(in: 51000...62000)
  let mac = LiveLink(loopbackSecret: key, port: port, server: true)
  let phone = LiveLink(loopbackSecret: key, port: port, server: false)
  let bound = DispatchSemaphore(value: 0), started = DispatchSemaphore(value: 0)
  let paused = DispatchSemaphore(value: 0), resumed = DispatchSemaphore(value: 0)
  let received = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
  let keyframe = DispatchSemaphore(value: 0)
  mac.onListening = { bound.signal() }
  for endpoint in [mac, phone] {
    endpoint.onConnected = { started.signal() }
    endpoint.onRecovery = { ready in
      if ready { resumed.signal() } else { paused.signal() }
    }
    endpoint.onEnd = { reason in
      require(reason == "Session ended.", "unexpected termination: " + reason)
      ended.signal()
    }
  }
  mac.onMessage = { kind, data in
    require(kind == .audio && data == media, "stale audio must never cross a reconnect")
    received.signal()
  }
  phone.onMessage = { kind, _ in
    if kind == .requestKeyframe { keyframe.signal() }
  }
  mac.start()
  wait(bound, "recovery listener")
  phone.start()
  wait(started, "first session")
  wait(started, "both peers")
  phone.send(.audio, media)
  wait(received, "initial media")
  for initiator in [mac, phone, mac] {
    initiator.reconnect()
    wait(paused, "pause local")
    wait(paused, "pause peer")
    phone.send(.audio, Data([1,2]))
    let other = LiveLink(loopbackSecret: key, port: port, server: false)
    other.onConnected = { require(false, "new call entered old session") }
    other.start()
    wait(resumed, "restore original call")
    wait(resumed, "restore both ends")
    other.stop()
    wait(keyframe, "require fresh frame")
    phone.send(.audio, media)
    wait(received, "audio after reconnect")
  }
  require(started.wait(timeout: .now()) == .timedOut, "duplicate call startup")
  phone.stop()
  wait(ended, "local hangup")
  wait(ended, "intentional end delivered")
  require(paused.wait(timeout: .now()) == .timedOut, "intentional end must not reconnect")
  print("Both peers resumed three TLS pairs, rejected takeover and stale data, then ended once")
}
testRecovery()

// Cellular-like outage: drop entire connection attempts for longer than the
// old hangup threshold, not just individual media packets on a healthy link.
func testOutage(_ expire: Bool, cancel: Bool = false) {
  let port = UInt16.random(in: 51000...62000)
  let mac = LiveLink(loopbackSecret: key, port: port, server: true)
  let phone = LiveLink(loopbackSecret: key, port: port, server: false)
  let ready = DispatchSemaphore(value: 0), established = DispatchSemaphore(value: 0)
  let dropped = DispatchSemaphore(value: 0), audio = DispatchSemaphore(value: 0)
  let result = DispatchSemaphore(value: 0), closed = DispatchSemaphore(value: 0)
  var attempts = 0
  var since = 0.0
  mac.onListening = { ready.signal() }
  mac.onConnected = { established.signal() }
  phone.onConnected = { established.signal() }
  mac.onMessage = { k, _ in if k == .audio { audio.signal() } }
  phone.onMessage = { k, _ in if k == .status { established.signal() } }
  mac.onRecovery = { restored in
    if !restored { since = ProcessInfo.processInfo.systemUptime; dropped.signal() }
    else {
      require(!expire && attempts >= 3 && ProcessInfo.processInfo.systemUptime - since >= 5,
              "premature resume")
      result.signal()
    }
  }
  phone.onRecovery = { [weak phone] restored in
    if restored { require(!expire, "expired link resumed"); phone?.send(.audio, media) }
  }
  mac.rejectResumeForTest = {
    attempts += 1
    return expire || ProcessInfo.processInfo.systemUptime - since < 5
  }
  mac.onEnd = { reason in
    if cancel {
      require(reason == "Session ended.", "local end during outage")
    } else if expire {
      let elapsed = ProcessInfo.processInfo.systemUptime - since
      require(elapsed >= LiveLink.recoveryWindow && elapsed < LiveLink.recoveryWindow + 1.5, "timeout duration")
      require(reason == LiveLink.recoveryFailed && attempts > 2, "bounded timeout: " + reason)
      result.signal()
    } else { require(reason == "Session ended.", "clean end: " + reason) }
    closed.signal()
  }
  phone.onEnd = { reason in
    require(reason == (expire && !cancel ? LiveLink.recoveryFailed : "Session ended."), "peer end: " + reason)
    closed.signal()
  }
  mac.start()
  wait(ready, "listener")
  phone.start()
  wait(established, "ready to receive")
  wait(established, "ready to send")
  phone.send(.audio, media)
  wait(audio, "pre-outage")
  mac.send(.status, status)
  wait(established, "return trip")
  mac.reconnect()
  wait(dropped, "connection reset")
  if cancel {
    phone.stop()
    mac.stop()
    wait(closed, "stop client during retry")
    wait(closed, "stop server during retry")
    require(result.wait(timeout: .now()+0.7) == .timedOut, "restart after end")
    print("End during outage cancelled retries")
    return
  }
  wait(result, "outage outcome", 18)
  if !expire {
    wait(audio, "post-outage audio")
    phone.stop()
  }
  wait(closed, "end 1")
  wait(closed, "end 2")
  print(expire ? "Persistent outage stopped safely" : "Five-second outage recovered after multiple failed attempts")
}
testOutage(false)
testOutage(true)

testOutage(true, cancel: true)
