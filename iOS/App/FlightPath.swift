import Foundation
import Network

/// Non-identifying diagnostics for local startup only. No host addresses,
/// bundle names, system errors, credentials, media, or user-entered text.
@MainActor final class FlightPath {
    enum Kind:String {case wifi, cellular, other, offline, unknown}
    private let monitor=NWPathMonitor()
    private(set) var kind:Kind = .unknown
    private let start=ProcessInfo.processInfo.systemUptime
    private var rows=[Step]()
    private var done=false
    private var setupAttempt=false
    private struct Step:Codable {
        let stage:String, path:String
        let ms:Int, mask:Int
    }
    init(){
        monitor.pathUpdateHandler={ [weak self] path in
            let next: Kind = path.status != .satisfied ? .offline :
                path.usesInterfaceType(.wifi) ? .wifi :
                path.usesInterfaceType(.cellular) ? .cellular : .other
            Task { @MainActor [weak self] in
                guard let self,!self.done,self.kind != next else {return}
                self.kind=next
                self.mark("path")
            }
        }
        monitor.start(queue:.main)
    }
    func mark(_ stage:String,_ mask:Int = -3){
        guard !done, rows.count < 48 else {return}
        if stage=="prepare" {setupAttempt=true}
        rows.append(Step(stage:stage,path:kind.rawValue,
                         ms:Int((ProcessInfo.processInfo.systemUptime-start)*1000),mask:mask))
        guard let data=try? JSONEncoder().encode(rows) else {return}
        if setupAttempt {
            try? data.write(to:URL.documentsDirectory.appending(path:"flight-setup.json"),options:[.atomic,.completeFileProtection])
        }
        try? data.write(to:URL.documentsDirectory.appending(path:"flight-link.json"),
                        options:[.atomic,.completeFileProtection])
    }
    func close(){done=true;monitor.cancel()}
    deinit {monitor.cancel()}
}
