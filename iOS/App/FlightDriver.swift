import Foundation
import CoreGraphics

/// All native operations are serialized, including close. Revocation uses the
/// native cancellation flag so a pending gesture can release its contact.
final class FlightDriver:@unchecked Sendable {
    private let work=DispatchQueue(label:"Mobile Dive • paired device",qos:.userInitiated)
    private let run=TestRun()
    private var context:OpaquePointer?
    private let lock=NSLock()
    private var cancelled=false
    private var stopped:Bool { lock.withLock{cancelled} }
    var size:CGSize = .zero // initialized once on the main actor before open
    private var cache=[String:String]()
    func stop(){lock.withLock{cancelled=true};run.cancel()}
    private func serial<T:Sendable>(_ fn:@escaping @Sendable () -> T)async ->T {
        await withCheckedContinuation { c in work.async{ c.resume(returning:fn()) } }
    }
    func open(_ pairing:Data)async->FlightOpening {
        await serial { [self] in
            guard !stopped else {return .local}
            guard run.connect(pairing) else {return run.opening}
            guard !stopped else {return .local}
            context=flight_context_new()
            return context != nil ? .ready : .context
        }
    }
    func support() async -> FlightSupport {
        await serial { [self] in
            guard !stopped, let device=run.device else {return .unknown}
            return FlightSupport(rawValue:flight_image_probe(device)) ?? .unknown
        }
    }
    func installedImageStatus() async -> Int32 {
        await serial { [self] in
            guard !stopped,let device=run.device else {return 0}
            return flight_image_installed(device)
        }
    }
    func appleRequest(_ directory:URL) async -> Data? {
        await serial { [self] in
            guard !stopped,let device=run.device else {return nil}
            var bytes:UnsafeMutablePointer<UInt8>?
            var count=0
            let status=flight_image_request(device,directory.path,&bytes,&count)
            defer {if let bytes {flight_image_free(bytes,count)}}
            guard status==1,!stopped,let bytes,(1...262144).contains(count) else {return nil}
            return Data(bytes:bytes,count:count)
        }
    }
    func installSupport(_ directory:URL,ticket:Data) async -> Int32 {
        await serial { [self] in
            guard !stopped,let device=run.device,(1...1048576).contains(ticket.count) else {return 0}
            let status=ticket.withUnsafeBytes { raw in
                flight_image_install(device,directory.path,raw.bindMemory(to:UInt8.self).baseAddress,raw.count)
            }
            return status
        }
    }
    func close()async {
        stop()
        await serial { [self] in
            if let context {flight_context_free(context);self.context=nil}
            run.close();cache.removeAll()
        }
    }
    private func read(_ inspect:Bool,_ point:CGPoint?,_ timeout:UInt32)->FlightScene? {
        guard !stopped,let d=run.device,let context else {return nil}
        let raw:UnsafeMutablePointer<CChar>?
        if let point {
            raw=flight_context_tap_read(context,d,point.x,point.y,size.width,size.height,timeout)
        } else {raw=flight_context_read(context,d,inspect,timeout)}
        guard let raw else {return nil}
        defer {rr_string_free(raw)}
        let n=strnlen(raw,4097)
        guard n>0,n<=4096 else {return nil}
        return try? JSONDecoder().decode(FlightScene.self,from:Data(bytes:raw,count:n))
    }
    func current(inspect:Bool=false,point:CGPoint?=nil,budget:UInt32=650)async ->FlightScene? {
        await serial{[self] in read(inspect,point,budget)}
    }
    func resolve(_ name:String)async->String? {
        guard FlightPolicy.permittedLabel(name) else {return nil}
        return await serial{[self] in
            guard !stopped,let device=run.device else {return nil}
            let key=name.lowercased()
            if let target=cache[key]{return target}
            let found:String?
            if let p=flight_resolve_application(device,name){
                defer {rr_string_free(p)}
                found=String(validatingCString:p)
            } else {found=nil}
            guard let id=found,FlightPolicy.allowed(id),!stopped else {return nil}
            cache[key]=id
            return id
        }
    }
    enum Delivery {case sent, changed, uncertain}
    // The only gesture allowed from inside Flight, before the live command
    // channel is armed. The caller has just verified sharing and owner focus.
    func issueHomeFromFlight(before:TimeInterval)async->Delivery {
        await serial{[self] in
            guard !stopped,let d=run.device,let front=read(false,nil,900),front.valid,
                  front.pid==ProcessInfo.processInfo.processIdentifier,
                  front.bundle==Bundle.main.bundleIdentifier,
                  !stopped,ProcessInfo.processInfo.systemUptime<before else {return .changed}
            return TapReceipt.consume(rr_device_button(d,"home")){rr_string_free($0)} == .accepted ? .sent:.uncertain
        }
    }
    func issue(_ input:Gesture,app:String?=nil,expected:Int32,before:TimeInterval)async ->Delivery {
        guard FlightPolicy.supports(input) else {return .changed}
        return await serial { [self] in
            guard !stopped,let d=run.device,
                  let front=read(false,nil,520),front.valid,front.pid==expected,!front.blocked,
                  ProcessInfo.processInfo.systemUptime<before,!stopped else {return .changed}
            let p:UnsafeMutablePointer<CChar>?
            switch input {
            case let .open(name):
                guard let app,cache[name.lowercased()]==app,FlightPolicy.allowed(app) else {return .changed}
                p=rr_device_activate(d,app)
            case let .tap(x,y):p=rr_device_tap(d,x,y)
            case let .drag(x,y,a,b,t):p=rr_device_swipe(d,x,y,a,b,UInt32(t*1000))
            case let .text(text):p=rr_device_type(d,text)
            case .enter:p=rr_device_type(d,"\n")
            case .erase:p=rr_device_type(d,"\u{8}")
            case .home:p=rr_device_button(d,"home")
            case .spotlight:p=rr_device_button(d,"spotlight")
            case .switcher:p=rr_device_button(d,"appswitcher")
            }
            return TapReceipt.consume(p){rr_string_free($0)} == .accepted ? .sent : .uncertain
        }
    }
}
