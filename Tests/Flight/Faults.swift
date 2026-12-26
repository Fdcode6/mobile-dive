import Foundation

/// Offline checks of the failure catalogue, port choice and connection plan.
/// The driver, route and lookup are local stand-ins.
@MainActor final class RecoveryTunnel {
    var connected=true, shared=false, displaced=false
    var followed=[UInt16](), searches=[Bool](), starts=[UInt16](), closed=0
    static var made=[RecoveryTunnel]()
    init(){Self.made.append(self)}
    func start(service:UInt16) async throws {starts.append(service)}
    func close() async -> Bool {closed+=1;return true}
    func follow(_ port:UInt16) async {followed.append(port)}
    func search(_ on:Bool) async {searches.append(on)}
    func progress() async -> Int {7}
}
@MainActor final class FlightDriver {
    struct Sweep {var port:UInt16?=nil;var tried=0,milliseconds=0;var answeredForAll=false}
    static var plan:(UInt16,Int)->(FlightStage,FlightCause)={_,_ in (.done,.none)}
    static var sweep=Sweep()
    static var opens=[UInt16](), skipped:[UInt16]?
    var closed=false
    func open(_ data:Data,port:UInt16) async -> FlightAttempt {
        precondition(!closed)
        Self.opens.append(port)
        let result=Self.plan(port,Self.opens.count)
        return .at(result.0,result.1,port:port,ms:5)
    }
    func sweep(skipping ports:[UInt16]) async -> Sweep {Self.skipped=ports;return Self.sweep}
    func close() async {closed=true}
}
@MainActor final class FlightPath {
    enum Kind {case wifi,cellular,offline,other,unknown}
    var kind=Kind.wifi, extraCellular=false, stages=[String](), facts=[String:String]()
    var hasCellular:Bool { kind == .cellular || extraCellular }
    func mark(_ stage:String,_ mask:Int = -3,note:String?=nil){stages.append(stage)}
    func fact(_ name:String,_ value:String){facts[name]=value}
}

@main @MainActor struct FaultChecks {
    static var count=0
    static func check(_ ok:Bool,_ name:String){precondition(ok,name);count+=1}

    struct Trial {var fault:FlightFault?;var opens:[UInt16];var path:FlightPath;var routes:[RecoveryTunnel];var said:[String]}
    static func connect(adverts:[FlightPort.Advert]=[],denied:Bool=false,kind:FlightPath.Kind = .wifi,extraCellular:Bool=false,
                        sweep:FlightDriver.Sweep=FlightDriver.Sweep(),
                        leave:((FlightPath)->Void)?=nil,plan:@escaping (UInt16,Int)->(FlightStage,FlightCause)) async -> Trial {
        for key in ["flight.port","flight.port.boot"] {UserDefaults.standard.removeObject(forKey:key)}
        FlightDriver.plan=plan;FlightDriver.opens=[];FlightDriver.skipped=nil;FlightDriver.sweep=sweep;RecoveryTunnel.made=[]
        let path=FlightPath();path.kind=kind;path.extraCellular=extraCellular
        var said=[String](),renewed=0
        let link=FlightConnector(route:RecoveryTunnel(),driver:FlightDriver(),path:path,host:.init(
            check:{},waitActive:{_ in},say:{said.append($0)},leaveCellular:leave.map{change in {change(path)}},
            renewed:{_,_ in renewed+=1},look:{.init(adverts:adverts,denied:denied)}))
        do {
            try await link.open(Data([1]))
            check(FlightPort.remembered()==FlightDriver.opens.last,"a working port is remembered")
            check(renewed==RecoveryTunnel.made.count-1,"the owner of the link learns about a new route")
            return Trial(fault:nil,opens:FlightDriver.opens,path:path,routes:RecoveryTunnel.made,said:said)
        } catch {
            check(FlightPort.remembered()==nil,"a failure is never remembered")
            return Trial(fault:error as? FlightFault,opens:FlightDriver.opens,path:path,routes:RecoveryTunnel.made,said:said)
        }
    }

    static func main() async throws {
        catalogue()
        try guide()
        ports()
        await loopback()
        await plan()
        for key in ["flight.port","flight.port.boot"] {UserDefaults.standard.removeObject(forKey:key)}
        print("Passed \(count) failure, port and connection checks.")
    }

    static func catalogue() {
        let all=FlightFault.all
        check(Set(all.map(\.code)).count==all.count,"codes are unique")
        check(Set(all.map(\.title)).count>=all.count-1,"titles tell failures apart")
        for fault in all {
            check((10...79).contains(fault.code),"code range")
            check(!fault.title.isEmpty && fault.title.count<=38,"\(fault.label) title fits: \(fault.title.count)")
            check(!fault.message.isEmpty && fault.message.count<=190,"\(fault.label) message length \(fault.message.count)")
            check(![70,74].contains(fault.code) == !fault.steps.isEmpty,"\(fault.label) says what to do")
            check(fault.steps.allSatisfy{($0.hasSuffix(".") || $0.hasSuffix("。")) && $0.count<=190},"\(fault.label) steps are sentences")
            check(fault.link.scheme == "https","guide link")
            check(fault.traced("x").trace=="x" && fault.traced("x")==fault,"a trace never changes identity")
        }
        // Every outcome maps to one explained failure.
        for stage in FlightStage.allCases {
            for cause in FlightCause.allCases where !(stage == .done && cause == .none) {
                let attempt=FlightAttempt.at(stage,cause,port:49152,ms:1)
                check(attempt.opening != .ready,"only a finished link is ready")
                check(all.contains(.opening(FlightFinding(last:attempt))),"\(attempt.line) is explained")
            }
        }
        func fault(_ stage:FlightStage,_ cause:FlightCause,_ edit:(inout FlightFinding)->Void={_ in})->Int {
            var finding=FlightFinding(last:.at(stage,cause));edit(&finding)
            return FlightFault.opening(finding).code
        }
        check(fault(.greeting,.timeout)==31,"silent port, nothing found")
        check(fault(.greeting,.timeout){$0.searched=true;$0.answeredForAll=true}==32,"another VPN answers for every port")
        check(fault(.dial,.refused){$0.cellularOnly=true}==30,"cellular only")
        check(fault(.dial,.refused){$0.localNetworkDenied=true}==10,"lookup blocked")
        check(fault(.dial,.refused){$0.localNetworkDenied=true;$0.searched=true}==31,"a full search needs no lookup")
        check(fault(.dial,.refused){$0.developerMode=false}==40,"Developer Mode explains the rest")
        check(fault(.dial,.refused){$0.developerMode=nil}==31,"unknown is not off")
        check(fault(.verify,.rejected)==33 && fault(.pairing,.rejected)==33,"pair again")
        check(fault(.verify,.identity)==34 && fault(.verify,.closed)==35,"identity and stall")
        check(fault(.tunnel,.timeout)==36 && fault(.listener,.timeout)==36 && fault(.services,.timeout)==37,"later stages")
    }

    /// The guide has one section per code, and the same first fix.
    static func guide() throws {
        let text=try String(contentsOfFile:"Docs/Troubleshooting.md",encoding:.utf8)
        for fault in FlightFault.all {
            check(text.contains("\n### \(fault.label)\n"),"\(fault.label) has a section")
        }
        let sections=text.components(separatedBy:"\n### MD-").dropFirst().compactMap{Int($0.prefix(2))}
        check(Set(sections)==Set(FlightFault.all.map(\.code)) && sections.count==FlightFault.all.count,"no stale sections")
    }

    static func ports() {
        func order(_ adverts:[(UInt16,Bool)],_ remembered:UInt16?=nil)->[UInt16] {
            FlightPort.order(.init(adverts:adverts.map{.init(port:$0.0,local:$0.1)}),remembered:remembered)
        }
        check(order([])==[49152],"usual port without a lookup")
        check(order([(58104,true)])==[58104,49152],"this phone's record first")
        check(order([(55021,false),(58104,true)],50000)==[58104,50000,49152,55021],"another phone's port last")
        check(order([(49152,true),(49152,false)],49152)==[49152],"no repeats")
        check(order([(80,true),(62078,true)],443)==[49152],"never a system port")
        check(order((0..<20).map{(UInt16(50000+$0),false)}).count==7,"a crowded network stays bounded")
        let store=UserDefaults(suiteName:"flight.port.test")!
        store.removePersistentDomain(forName:"flight.port.test")
        check(FlightPort.remembered(store:store,boot:1000)==nil,"nothing saved")
        FlightPort.remember(58104,store:store,boot:1000)
        check(FlightPort.remembered(store:store,boot:1004)==58104,"same boot")
        check(FlightPort.remembered(store:store,boot:5000)==nil && FlightPort.remembered(store:store,boot:0)==nil,"forgotten after a restart")
        store.set(80,forKey:"flight.port")
        check(FlightPort.remembered(store:store,boot:1000)==nil,"a damaged value is ignored")
        store.removePersistentDomain(forName:"flight.port.test")
        check(FlightPort.bootTime()>1_000_000_000,"boot time")
        check(LoopbackProbe.isVPN([100,64,0,2]) && LoopbackProbe.isVPN([10,8,0,2]) && LoopbackProbe.isVPN([192,168,9,2]),"VPN addresses")
        check(!LoopbackProbe.isVPN([192,0,0,6]) && !LoopbackProbe.isVPN([10,7,0,2]) && !LoopbackProbe.isVPN([]),"system and own tunnels")
    }

    static func loopback() async {
        let here=await LoopbackProbe.returns(to:"127.0.0.1")
        check(here,"an address that returns here")
        let bad=await LoopbackProbe.returns(to:"not an address")
        check(!bad,"no address")
    }

    static func plan() async {
        var t=await connect{_,_ in (.done,.none)}
        check(t.fault==nil && t.opens==[49152] && t.routes.count==1,"direct")
        check(t.path.facts["Port"]=="usual" && t.routes[0].searches.isEmpty,"no search when it isn't needed")

        // The report behind this change: 49152 accepts and never answers.
        t=await connect(adverts:[.init(port:58104,local:true)]){port,_ in port==58104 ? (.done,.none):(.greeting,.timeout)}
        check(t.fault==nil && t.opens==[58104] && t.path.facts["Port"]=="moved","the advertised port comes first")
        t=await connect(sweep:.init(port:58104,tried:8953,milliseconds:2900)){port,_ in port==58104 ? (.done,.none):(.greeting,.timeout)}
        check(t.fault==nil && t.opens==[49152,58104],"a silent port is tried once, then the search finds the service")
        check(FlightDriver.skipped==[] && t.routes[0].searches==[true,false] && t.routes[0].followed.last==58104,"search is bounded and followed")
        // The service was slow once. The search greets it again and it answers.
        t=await connect(sweep:.init(port:49152,tried:1)){_,n in n==1 ? (.greeting,.timeout):(.done,.none)}
        check(t.fault==nil && t.opens==[49152,49152],"a briefly silent service is still found")
        t=await connect(adverts:[.init(port:55021,local:false)]){port,_ in port==55021 ? (.dial,.refused):(.done,.none)}
        check(t.opens==[49152],"another phone's port isn't needed")

        t=await connect{_,n in n==1 ? (.dial,.timeout):(.done,.none)}
        check(t.fault==nil && t.opens.count==2,"one quick retry")
        t=await connect{_,_ in (.dial,.refused)}
        check(t.fault?.code==31 && t.fault?.trace?.contains("searched")==true && t.opens==[49152,49152],"nothing found anywhere")
        t=await connect(sweep:.init(tried:49,answeredForAll:true)){_,_ in (.greeting,.closed)}
        check(t.fault?.code==32,"something answers for the address")
        t=await connect(denied:true){_,_ in (.done,.none)}
        check(t.fault==nil,"the usual port needs no Local Network permission")

        // Recognized, then stalled. Two fresh routes, never another port.
        t=await connect{_,n in n<3 ? (.tunnel,.timeout):(.done,.none)}
        check(t.fault==nil && t.opens==[49152,49152,49152] && t.routes.count==3,"a stalled tunnel gets a new route")
        check(t.routes[0].closed==1 && t.routes[1].closed==1 && t.routes[2].starts==[49152],"old routes close first")
        t=await connect{_,_ in (.services,.timeout)}
        check(t.fault?.code==37 && t.opens.count==3,"retries are bounded")
        for (cause,code) in [(FlightCause.rejected,33),(.identity,34)] {
            t=await connect(adverts:[.init(port:55021,local:false)]){_,_ in (.verify,cause)}
            check(t.fault?.code==code && t.opens==[49152],"a definite answer is final")
        }

        t=await connect(kind:.cellular){_,_ in (.dial,.refused)}
        check(t.fault?.code==30 && t.opens==[49152],"cellular without a way to ask")
        t=await connect(kind:.cellular,leave:{$0.kind = .offline}){_,n in n<3 ? (.dial,.refused):(.done,.none)}
        check(t.fault==nil && t.opens.count==3,"works once cellular is off")
        t=await connect(kind:.cellular,leave:{_ in}){_,_ in (.dial,.refused)}
        check(t.fault?.code==30 && FlightDriver.skipped==nil,"never searches on cellular")

        // Mixed Wi-Fi (e.g. CarPlay / weak hotspot / VPN) + active 4G cellular:
        // real Wi-Fi still connects immediately without bothering the owner,
        // while all-ports-refused falls back to the 2s Airplane Mode handshake instead of MD-31.
        var askedMixedLeave=false
        t=await connect(kind:.wifi,extraCellular:true,leave:{_ in askedMixedLeave=true}){_,_ in (.done,.none)}
        check(t.fault==nil && !askedMixedLeave && t.opens==[49152],"working Wi-Fi with active cellular connects directly")
        t=await connect(kind:.wifi,extraCellular:true,leave:{$0.kind = .offline;$0.extraCellular=false}){_,n in n<3 ? (.dial,.refused):(.done,.none)}
        check(t.fault==nil && t.opens.count==3,"mixed Wi-Fi + cellular recovers after Airplane Mode toggle")
        t=await connect(kind:.wifi,extraCellular:true){_,_ in (.dial,.refused)}
        check(t.fault?.code==30,"mixed Wi-Fi + cellular without leave handler reports MD-30 instead of MD-31")
    }
}
