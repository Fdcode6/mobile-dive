import CryptoKit
import Foundation
import Network

let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
let config = LiveConfig(host: "nearby", phone: "nearby", name: "Test", secret: key)
let server = LiveLink(config: config, server: true)
let check = LiveLink(config: config, server: false, probe: true)
let phone = LiveLink(config: config, server: false)
let registered = DispatchSemaphore(value: 0)
let probed = DispatchSemaphore(value: 0)
let receipt = DispatchSemaphore(value: 0)
let id = UUID()
server.onAvailability = {
  if $0 {
    print("Bonjour service registered")
    registered.signal()
  }
}
check.onProbe = { travel in
  precondition(!travel)
  print("Secure probe successful")
  probed.signal()
}
check.onEnd = { reason in print("check:", reason) }
server.onEnd = { reason in print("server:", reason) }
server.onConnected = {
  precondition(!server.usingTailscale)
  print("mac accepted")
  server.send(.answer, LiveAnswer.pack("1,411", id: id))
}
phone.onConnected = { print("paired phone accepted") }
phone.onEnd = { reason in print("iOS:", reason) }
phone.onMessage = { kind, body in
  guard kind == .answer, let (uuid, value) = LiveAnswer.decode(body), value == "1,411", uuid == id
  else { fatalError() }
  phone.send(.status, LiveAnswer.receipt(uuid))
}
server.onMessage = { k, d in
  if k == .status && LiveAnswer.acknowledged(d) == id { receipt.signal() }
}
server.start()
guard registered.wait(timeout: .now() + 9) == .success else {
  print("Cannot register")
  exit(1)
}
check.start()
guard probed.wait(timeout: .now() + 12) == .success else {
  print("Cannot probe")
  exit(1)
}
phone.start()
guard receipt.wait(timeout: .now() + 12) == .success else {
  print("No ack")
  exit(1)
}
print("Answer receipt matched over Bonjour, TLS, zero Tailscale configuration.")
phone.stop()
server.stop()
Thread.sleep(forTimeInterval: 0.6)
