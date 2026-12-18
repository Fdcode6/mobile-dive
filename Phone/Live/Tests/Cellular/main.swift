// Run on macOS against a synthetic peer bound only to loopback on an ephemeral port.
import Foundation
import Network

let magic = Data("RPPairing".utf8)
let json = Data(#"{"message":{"plain":{"_0":{"response":{"_1":{"handshake":{"_0":{"deviceOptions":{}}}}}}}}}"#.utf8)
let frame = magic + Data([0,UInt8(json.count)]) + json
for count in 0..<frame.count { precondition(LocalHello.classify(frame.prefix(count)) == nil) }
precondition(LocalHello.classify(frame) == .hello)
precondition(LocalHello.classify(magic + Data([0,2]) + Data("{}".utf8)) == .invalid)
precondition(LocalHello.classify(magic + Data([255,255])) == .invalid)
precondition(LocalHello.classify(Data(repeating: 0, count: 20)) == .invalid)
let params = NWParameters.tcp
params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1",port: .any)
let server = try NWListener(using: params)
var client: LocalHello?
var peer: NWConnection?
let expected: [LocalHello.Result] = [.hello,.invalid,.closed,.silent]
var step = 0
func run() {
    let n = step
    client = LocalHello(testPort: server.port!)
    client!.start { result in
        precondition(step == n && result == expected[n], "step \(n): \(result)")
        print("PASS", result.rawValue)
        peer?.cancel()
        step += 1
        if step == expected.count {
            server.cancel()
            exit(0)
        }
        run()
    }
}
server.stateUpdateHandler = { state in
    if case .ready = state { run() }
    if case .failed(let error) = state { fatalError(error.localizedDescription) }
}
server.newConnectionHandler = { connection in
    peer = connection
    connection.start(queue: .main)
    connection.receive(minimumIncompleteLength: 11, maximumLength: 11) { head,_,_,_ in
        guard let head,head.starts(with: magic) else { fatalError("Wrong framing") }
        let count = head.suffix(2).reduce(0) { ($0 << 8) | Int($1) }
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { data,_,_,_ in
            var item = try! JSONSerialization.jsonObject(with: data!) as Any
            for key in ["message","plain","_0","request","_0","handshake","_0","hostOptions","attemptPairVerify"] {
                item = (item as! [String:Any])[key]!
            }
            precondition(item as? Bool == true)
            switch step {
            case 0:
                connection.send(content: frame.prefix(3),completion:.contentProcessed { _ in
                    connection.send(content: frame.dropFirst(3), completion: .idempotent)
                })
            case 1: connection.send(content: Data(repeating: 0,count: 11),completion:.idempotent)
            case 2: connection.cancel()
            default: break
            }
        }
    }
}
server.start(queue: .main)
DispatchQueue.main.asyncAfter(deadline: .now()+5) { exit(1) }
dispatchMain()
