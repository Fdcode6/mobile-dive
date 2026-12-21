import Foundation

// In-memory IPv4/TCP test vectors. This executable opens no sockets.
private var tests = 0
private func verify(_ condition: Bool, _ name: String) {
    guard condition else { fatalError("Route check failed: \(name)") }
    tests += 1
}

private func put(_ n: UInt16, at i: Int, in data: inout [UInt8]) {
    data[i] = UInt8(n >> 8)
    data[i+1] = UInt8(truncatingIfNeeded: n)
}

private func checksum(_ bytes: [UInt8]) -> UInt16 {
    var sum = 0
    for i in stride(from: 0, to: bytes.count, by: 2) {
        sum += Int(bytes[i]) << 8
        if i+1 < bytes.count { sum += Int(bytes[i+1]) }
    }
    while sum > 65535 { sum = (sum & 65535) + (sum >> 16) }
    return ~UInt16(sum)
}

private func transportChecksum(_ bytes: [UInt8]) -> UInt16 {
    let size = bytes.count - 20
    let pseudo = Array(bytes[12..<20]) + [0, 6, UInt8(size >> 8), UInt8(truncatingIfNeeded: size)]
    return checksum(pseudo + bytes.dropFirst(20))
}

private let service: UInt16 = 49152
private let client: UInt16 = 49825
private let followup: UInt16 = 60002
private let next: UInt16 = 65535
private func packet(_ source: UInt16 = client, _ target: UInt16 = service,
                    _ flags: UInt8 = 2, payload: [UInt8] = [], options: Bool = false) -> Data {
    var b = [UInt8](repeating: 0, count: 40)
    if options { b += [2,4,5,180] }
    b += payload
    b[0] = 0x45
    put(UInt16(b.count), at: 2, in: &b)
    b[6] = 0x40
    b[8] = 64
    b[9] = 6
    b[12..<20] = [10,7,0,2,10,7,0,1]
    put(source, at: 20, in: &b)
    put(target, at: 22, in: &b)
    b[32] = options ? 0x60 : 0x50
    b[33] = flags
    put(checksum(Array(b.prefix(20))), at: 10, in: &b)
    put(transportChecksum(b), at: 36, in: &b)
    return Data(b)
}
private func shouldReflect(_ frame: Data, on path: inout RecoveryRoute) {
    guard let result = path.reflect(frame) else { fatalError("Refused valid local flow") }
    var expected = Array(frame)
    expected.swapAt(15,19)
    verify(Array(result) == expected, "only final address octets changed")
    verify(checksum(Array(result.prefix(20))) == 0, "IP header checksum after reflection")
    verify(transportChecksum(Array(result)) == 0, "TCP checksum after reflection")
}

verify(RecoveryRoute.acceptsStart(UUID().uuidString), "UUID launch")
for text in [nil, "", "start", "x" + UUID().uuidString, String(repeating: "x", count: 36)] {
    verify(!RecoveryRoute.acceptsStart(text), "invalid launch")
}
#if DIVE_FLIGHT
verify(RecoveryRoute.lifetime == 720, "Flight time limit")
#else
verify(RecoveryRoute.lifetime == 150, "Solo time limit")
#endif
verify(RecoveryRoute.interface == "10.7.0.2", "interface")
verify(RecoveryRoute.destination == "10.7.0.1" && RecoveryRoute.hostMask == "255.255.255.255", "one peer")

var path = RecoveryRoute()
let valid = packet()
for length in 0..<40 { verify(path.reflect(valid.prefix(length)) == nil, "truncated") }
let bad: [(Int,UInt8)] = [
    (0,0x65), (0,0x46), (2,1), (3,39), (3,41), (6,0x20), (6,0x80), (7,1), (8,0), (9,17),
    (12,11), (13,8), (14,1), (15,1), (16,11), (17,9), (18,1), (19,2),
    (32,0x40), (32,0x60), (33,0), (33,3), (33,5), (33,6)
]
for (index,value) in bad {
    var changed = valid
    changed[index] = value
    verify(path.reflect(changed) == nil, "invalid header at byte \(index)")
}
for invalid in [packet(1234),packet(client,443),packet(service,service),packet(client,service,0x10),
                packet(service,client,0x12),packet(client,followup)] {
    verify(path.reflect(invalid) == nil, "unrelated or unopened TCP flow")
}
let slice = (Data([8,7,6]) + valid).dropFirst(3)
shouldReflect(slice, on: &path)
shouldReflect(valid, on: &path)
shouldReflect(packet(service,client,0x12,options:true), on: &path)
verify(path.reflect(packet(next,followup)) == nil, "SYN ACK alone cannot open another flow")
verify(path.reflect(packet(service,next,0x18,payload:[1])) == nil, "unrelated response")
shouldReflect(packet(service,client,0x18,payload:[4,5,6]), on: &path)
verify(path.reflect(packet(next,followup,0x10)) == nil, "new flow must open with SYN")
shouldReflect(packet(next,followup), on: &path)
shouldReflect(packet(followup,next,0x12), on: &path)
shouldReflect(packet(next,followup,0x18,payload:[UInt8](repeating:0x4c,count:1433)), on: &path)
shouldReflect(packet(followup,next,0x11), on: &path)
shouldReflect(packet(next,followup,0x10), on: &path)
shouldReflect(packet(next-1,followup), on: &path)
verify(path.reflect(packet(client,followup+1)) == nil, "unrelated high port")
verify(path.reflect(packet(client,22)) == nil, "no other services")
var restarted=RecoveryRoute()
verify(restarted.reflect(packet(next,followup)) == nil, "reset on next attempt")

#if DIVE_FLIGHT
private let query = Data([0x44, 1])
private func expect(_ path: RecoveryRoute, _ value: UInt8, _ name: String) {
    verify(path.statusReply(to: query, active: true) == Data([1, value]), name)
}
var stats = RecoveryRoute()
for wrong in [Data(), Data([0x44]), Data([0x43, 1]), Data([0x44, 2]), Data([0x44, 1, 0])] {
    verify(stats.statusReply(to: wrong, active: true) == nil, "invalid diagnostics request")
}
expect(stats, 0, "empty route")
shouldReflect(valid, on: &stats)
shouldReflect(valid, on: &stats)
expect(stats, 0x03, "client opened control once or more")
shouldReflect(packet(service, client, 0x12), on: &stats)
expect(stats, 0x07, "control SYN ACK")
shouldReflect(packet(client, service, 0x18, payload: [1]), on: &stats)
expect(stats, 0x07, "client data is not a service reply")
shouldReflect(packet(service, client, 0x18, payload: [2], options: true), on: &stats)
expect(stats, 0x17, "reply data")
shouldReflect(packet(next, followup), on: &stats)
expect(stats, 0x37, "follow-up open")
shouldReflect(packet(followup, next, 0x12), on: &stats)
expect(stats, 0x77, "follow-up reply")
verify(stats.reflect(packet(client, followup + 1)) == nil, "still reject another destination")
expect(stats, 0xf7, "rejection is sticky")
verify(stats.statusReply(to: query, active: false) == nil, "inactive route reveals nothing")
stats = RecoveryRoute()
expect(stats, 0, "replacement route clears all bits")
shouldReflect(valid, on: &stats)
shouldReflect(packet(client, service, 0x14), on: &stats)
expect(stats, 0x03, "client reset never reports a service reset")
let resetSlice = (Data([7,6,5]) + packet(service, client, 0x14)).dropFirst(3)
shouldReflect(resetSlice, on: &stats)
expect(stats, 0x0f, "server reset counts as a response without data")
verify(stats.reflect(packet(next, followup)) == nil, "reset cannot permit follow-up traffic")
expect(stats, 0x8f, "reset plus rejected follow-up")
stats = RecoveryRoute()
verify(stats.reflect(packet(service, next, 0x14)) == nil, "unrelated reset ignored")
expect(stats, 0x81, "unrelated traffic only records receipt and rejection")
stats = RecoveryRoute()
stats.recordRejection()
expect(stats, 0x81, "unsupported family")
#endif
print("Passed \(tests) recovery route checks.")
