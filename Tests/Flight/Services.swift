#if !targetEnvironment(simulator)
#error("Never build service doubles for iPhone")
#endif
import Foundation
import UIKit
@MainActor final class SelfPair {
    var onPublished:(()->Void)?
    func start(completion:@escaping(Result<Data,Error>)->Void){completion(.success(Data([1])))}
    func cancel(){}
}
@MainActor final class RecoveryTunnel {
    func start()async throws {try await Task.sleep(for:.milliseconds(80))}
    func requestStop(){}
    func close()async->Bool {true}
    func remove()async throws {}
}
private final class TestRun:@unchecked Sendable {
    func cancel(){}
    func close(){}
    var opening:FlightOpening { .ready }
    func connect(_ data:Data)->Bool{true}
    func send(_ point:CGPoint)->TapReceipt {
        // Simulates only a successful transport response. It cannot register a hit.
        Thread.sleep(forTimeInterval:3.0)
        return TapReceipt.consume(strdup(#"{"ok":true,"ms":56,"reconnected":false}"#)) {free($0)}
    }
    func offMain<T:Sendable>(_ work:@escaping @Sendable ()->T)async->T {await Task.detached{work()}.value}
}
private enum PairStore {
    static var token:Data? = ProcessInfo.processInfo.arguments.contains("--test-paired") ? Data([1]) : nil
    static var present:Bool {token != nil}
    static func save(_ data:Data)throws{token=data}
    static func read()throws->Data{guard let token else {throw RecoveryError.pairing};return token}
    static func clear()throws{token=nil}
}
