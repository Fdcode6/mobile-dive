import Foundation
import Network
import OSLog

/// Non-identifying diagnostics for local startup only. No host addresses,
/// bundle names, system errors, credentials, media, or user-entered text.
@MainActor final class FlightPath {
    enum Kind:String {case wifi, cellular, other, offline, unknown}
    private static let log=Logger(subsystem:"Mobile Dive",category:"setup")
    // With a VPN on, the default path can hide the interface underneath it.
    private let monitor=NWPathMonitor(),wifi=NWPathMonitor(requiredInterfaceType:.wifi),cell=NWPathMonitor(requiredInterfaceType:.cellular)
    private var online=(any:false,wifi:false,cell:false)
    private(set) var kind:Kind = .unknown
    private let start:Double
    private var rows=[Step]()
    private var done=false
    private var setupAttempt=false
    /// Fixed facts for the report, in the order they were learned.
    private var facts=[(String,String)]()
    private struct Step:Codable {
        let stage:String, path:String
        let ms:Int, mask:Int
        var note:String?
    }
    init(start:Double=ProcessInfo.processInfo.systemUptime){
        self.start=start
        watch(monitor){$0.any=$1};watch(wifi){$0.wifi=$1};watch(cell){$0.cell=$1}
    }
    private func watch(_ source:NWPathMonitor,_ apply:@escaping @MainActor (inout (any:Bool,wifi:Bool,cell:Bool),Bool)->Void){
        source.pathUpdateHandler={ [weak self] path in
            let up=path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self,!self.done else {return}
                apply(&self.online,up)
                // Let the three first answers arrive before naming the network.
                try? await Task.sleep(for:.milliseconds(self.kind == .unknown ? 40:0))
                let next:Kind=self.online.wifi ? .wifi : self.online.cell ? .cellular : self.online.any ? .other : .offline
                guard !self.done,self.kind != next else {return}
                self.kind=next
                self.mark("path")
            }
        }
        source.start(queue:.main)
    }
    func mark(_ stage:String,_ mask:Int = -3,note:String?=nil){
        guard !done, rows.count < 96 else {return}
        if stage=="prepare" {setupAttempt=true}
        rows.append(Step(stage:stage,path:kind.rawValue,
                         ms:Int((ProcessInfo.processInfo.systemUptime-start)*1000),mask:mask,note:note))
        Self.log.notice("\(stage,privacy:.public) \(self.kind.rawValue,privacy:.public) \(note ?? "",privacy:.public)")
        guard let data=try? JSONEncoder().encode(rows) else {return}
        if setupAttempt {
            try? data.write(to:URL.documentsDirectory.appending(path:"flight-setup.json"),options:[.atomic,.completeFileProtection])
        }
        try? data.write(to:URL.documentsDirectory.appending(path:"flight-link.json"),
                        options:[.atomic,.completeFileProtection])
    }
    func fact(_ name:String,_ value:String){
        facts.removeAll{$0.0==name}
        facts.append((name,value))
    }
    /// Text the owner can read, copy and send. The same fixed words and numbers
    /// as above, plus the model and iOS version.
    func report(_ fault:FlightFault?)->String {
        var lines=[FlightReport.heading(fault),FlightReport.device,"Network: \(kind.rawValue)"]
        lines+=facts.map{"\($0.0): \($0.1)"}
        if let trace=fault?.trace {lines.append("Cause: \(trace)")}
        lines.append("Steps:")
        lines+=rows.suffix(60).map { row in
            let note=row.note.map{" · "+$0} ?? "", mask=row.mask>=0 ? " · route \(row.mask)":""
            return String(format:"%6.1fs  ",Double(row.ms)/1000)+row.stage+(row.stage=="path" ? " "+row.path:"")+note+mask
        }
        return lines.joined(separator:"\n")
    }
    func close(){done=true;[monitor,wifi,cell].forEach{$0.cancel()}}
    deinit {[monitor,wifi,cell].forEach{$0.cancel()}}
}

enum FlightReport {
    static func system(_ name:String)->String {
        var size=0
        guard sysctlbyname(name,nil,&size,nil,0)==0,(1..<256).contains(size) else {return "unknown"}
        var bytes=[CChar](repeating:0,count:size)
        guard sysctlbyname(name,&bytes,&size,nil,0)==0 else {return "unknown"}
        return String(cString:bytes)
    }
    static var version:String {
        let info=Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
    }
    static func heading(_ fault:FlightFault?)->String {
        "Mobile Dive \(version)"+(fault.map{" · \($0.label) \($0.title)"} ?? "")
    }
    static var device:String {
        let v=ProcessInfo.processInfo.operatingSystemVersion
        return "\(system("hw.machine")) · iOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) (\(system("kern.osversion")))"
    }
}
