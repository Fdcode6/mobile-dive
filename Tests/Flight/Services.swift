#if !targetEnvironment(simulator)
#error("Never build service doubles for iPhone")
#endif
import Foundation
import UIKit
@MainActor final class SelfPair {
    var onPublished:(()->Void)?
    func start(completion:@escaping(Result<Data,Error>)->Void){
        if ProcessInfo.processInfo.arguments.contains("--test-pair-timeout") {completion(.failure(FlightFault.pairTimeout))}
        else {completion(.success(Data([1])))}
    }
    func cancel(){}
}
@MainActor final class RecoveryTunnel {
    let shared=false
    func start(service:UInt16)async throws {try await Task.sleep(for:.milliseconds(80))}
    func requestStop(){}
    func close()async->Bool {true}
    func remove()async throws {}
}
enum FlightPort {
    static let usual:UInt16=49152
    static func remembered()->UInt16? {nil}
}
@MainActor final class FlightPath {
    func mark(_ stage:String,_ mask:Int = -3,note:String?=nil){}
    func close(){}
    func fact(_ name:String,_ value:String){}
    func report(_ fault:FlightFault?)->String {FlightPath.sample(fault)}
    static func sample(_ fault:FlightFault?)->String {
        """
        Mobile Dive 1.0 (18)\(fault.map{" · \($0.label) \($0.title)"} ?? "")
        iPhone18,1 · iOS 27.2.1 (24B156)
        Network: wifi
        Route: Mobile Dive Local
        Developer Mode: on
        Pairing service: not advertised
        Cause: greeting no-answer port 49152 4003 ms · searched
        Steps:
           0.1s  path wifi
           1.4s  opening
           5.4s  silent · greeting no-answer port 49152 4003 ms · route 7
           6.3s  search
          11.2s  search-empty · 16381 ports 4908 ms
        """
    }
}
@MainActor final class FlightDriver {
    func stop(){}
    func close()async {}
    func readPose()async->ScreenPose? {nil}
    func support()async->FlightSupport {.ready}
    func tapTarget(_ point:CGPoint)async->TapReceipt {
        // Simulates only a successful transport response. It cannot register a hit.
        try? await Task.sleep(for:.seconds(3))
        return TapReceipt.consume(strdup(#"{"ok":true,"ms":56,"reconnected":false}"#)) {free($0)}
    }
}
@MainActor final class FlightConnector {
    struct Host {
        let check:()throws->Void
        let waitActive:(Double)async throws->Void
        let say:(String)->Void
        var renewed:(RecoveryTunnel,FlightDriver)->Void={_,_ in}
    }
    let route:RecoveryTunnel,driver:FlightDriver
    init(route:RecoveryTunnel,driver:FlightDriver,path:FlightPath,host:Host){self.route=route;self.driver=driver}
    func open(_ pairing:Data)async throws {
        if ProcessInfo.processInfo.arguments.contains("--test-tap-fault") {throw FlightFault.tunnel}
    }
}
private enum PairStore {
    static var token:Data? = ProcessInfo.processInfo.arguments.contains("--test-paired") ? Data([1]) : nil
    static var present:Bool {token != nil}
    static func save(_ data:Data)throws{token=data}
    static func read()throws->Data{guard let token else {throw FlightFault.pairSaved};return token}
    static func clear()throws{token=nil}
}
