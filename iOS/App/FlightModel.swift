import Foundation
import SwiftUI
import Security
import UIKit

enum PairStore {
    static let query:[String:Any]=[kSecClass as String:kSecClassGenericPassword,
        kSecAttrService as String:"local.divelab.diveflight.pairing",
        kSecAttrAccount as String:"local",kSecAttrSynchronizable as String:false]
    static var present:Bool { SecItemCopyMatching(query as CFDictionary,nil)==errSecSuccess }
    static func save(_ bytes:Data)throws {
        guard !bytes.isEmpty, bytes.count<65536 else {throw FlightFault.pairSaved}
        let data:[String:Any]=[kSecValueData as String:bytes,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var code=SecItemUpdate(query as CFDictionary,data as CFDictionary)
        if code==errSecItemNotFound {code=SecItemAdd(query.merging(data){_,n in n} as CFDictionary,nil)}
        guard code==errSecSuccess else {throw FlightFault.pairSaved}
    }
    static func read()throws->Data {
        var q=query; q[kSecReturnData as String]=true
        var obj:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&obj)==errSecSuccess,let bytes=obj as? Data,!bytes.isEmpty else {throw FlightFault.pairSaved}
        return bytes
    }
    static func clear()throws {
        let code=SecItemDelete(query as CFDictionary)
        guard code==errSecSuccess || code==errSecItemNotFound else {throw FlightFault.pairSaved}
    }
}

// Only the paired device can authenticate. This diagnostic uses a separate connection
// and can issue only one tap while its own target is visible.
final class TestRun:@unchecked Sendable {
    let stop=UnsafeMutablePointer<UInt8>.allocate(capacity:1)
    var device:OpaquePointer?
    init(){stop.initialize(to:0)}
    deinit {stop.deinitialize(count:1);stop.deallocate()}
    func cancel(){rr_flag_raise(stop)}
    func connect(_ data:Data,port:UInt16)->FlightAttempt {
        guard device == nil else {return .at(.done,.internalError,port:port)}
        var result=FlightReach()
        device=data.withUnsafeBytes { raw in
            flight_reach_open(port,raw.bindMemory(to:UInt8.self).baseAddress,raw.count,stop,&result)
        }
        // An unknown number means the library is newer than this file.
        let attempt=FlightAttempt.at(FlightStage(rawValue:result.stage) ?? .done,FlightCause(rawValue:result.cause) ?? .internalError,
                                     port:port,ms:Int(result.total_ms))
        guard let device else {return attempt.opening == .ready ? .at(.done,.internalError,port:port) : attempt}
        rr_device_stop_at(device,stop)
        rr_device_bare_inputs(device,true)
        return .at(.done,.none,port:port,ms:attempt.milliseconds)
    }
    func send(_ point:CGPoint)->TapReceipt {
        guard let device,(0.35...0.65).contains(point.x),(0.3...0.7).contains(point.y) else {return .failed}
        return TapReceipt.consume(rr_device_tap(device,point.x,point.y)) {rr_string_free($0)}
    }
    func close() {
        if let device {rr_device_close(device);self.device=nil}
    }
}

@MainActor final class FlightModel:ObservableObject {
    @Published var paired=PairStore.present
    @Published private(set) var pairingRevision=0
    @Published var repairSuggested=false
    @Published var busy=false
    @Published var pairing=false
    @Published var title=""
    @Published var info=""
    @Published var hit=false
    @Published var armed=false
    /// The last failure, with its steps. The report has the same facts as text.
    @Published private(set) var fault:FlightFault?
    private(set) var report=""
    private var pending:SelfPair?
    private var tunnel=RecoveryTunnel()
    private var run:FlightDriver?
    private var task:Task<Void,Never>?
    private var events=[String]()
    weak var target:FlightTarget?
    private var expected:CGPoint?
    private var issued:TimeInterval=0
    private var touched=false
    private var now:TimeInterval {ProcessInfo.processInfo.systemUptime}
    private func mark(_ event:String){
        events.append(event)
        if let d=try? JSONEncoder().encode(events) {
            try? d.write(to:URL.documentsDirectory.appending(path:"flight-check.json"),options:[.atomic,.completeFileProtection])
        }
    }
    func pair(){
        guard !busy, !pairing else {return}
        hit=false;fault=nil;pairing=true;title="Preparing";info="Allow Local Network if asked."
        let request=SelfPair()
        pending=request
        events=[];mark("pair-started")
        request.onPublished={ [weak self] in
            self?.title="Choose Mobile Dive"
            self?.info="Open Settings → Privacy & Security → Developer Mode. Choose Mobile Dive, approve the pairing and come back. If Developer Mode isn’t there yet, wait 10 seconds and reopen Settings."
            self?.mark("advertised")
        }
        request.start { [weak self] result in
            guard let self else {return}
            self.pending=nil;self.pairing=false
            do {
                try PairStore.save(result.get())
                self.paired=true;self.repairSuggested=false;self.pairingRevision &+= 1; self.title="Paired";self.info=""
                self.mark("paired")
            } catch is CancellationError {
                self.title="";self.info=""
                self.mark("pair-cancelled")
            } catch {
                self.fail((error as? FlightFault) ?? .pairSetup)
                self.mark("pair-failed")
            }
        }
    }
    private func fail(_ problem:FlightFault,path:FlightPath?=nil) {
        fault=problem;title=problem.title;info=problem.message
        report=(path ?? FlightPath()).report(problem)
        if problem == .pairingRejected {repairSuggested=true}
    }
    func dismissFault() {
        guard !busy,!pairing else {return}
        fault=nil;title="";info=""
    }
    func forget() {
        guard !busy,!pairing else {return}
        busy=true;fault=nil
        Task {
            defer {busy=false}
            do {
                try await tunnel.remove();try PairStore.clear()
                paired=false;repairSuggested=false;hit=false;title="Pairing removed";info="Remove Mobile Dive in Developer Mode to revoke the iOS pairing too."
                mark("removed")
            } catch {fail((error as? FlightFault) ?? .vpnStop)}
        }
    }
    func stop() {
        pending?.cancel()
        run?.stop()
        armed=false;expected=nil
        task?.cancel()
        // The worker releases a contact on cancellation. Leave the route up
        // until it has done that, then close it in the common cleanup path.
        if run == nil {tunnel.requestStop()}
    }
    func leaving() {
        // The permission sheet may temporarily deactivate the app while the
        // tunnel is being approved. No touch can be queued at that point.
        if run != nil {stop()}
    }
    private func center()->CGPoint? {
        guard UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable,let v=target,
              let w=v.window, w.isKeyWindow, w.windowScene?.activationState == .foregroundActive,
              w.rootViewController?.presentedViewController==nil,!v.isHidden,v.alpha>0.95,
              v.isUserInteractionEnabled,v.bounds.width>80,v.bounds.height>80 else {return nil}
        let p=v.convert(CGPoint(x:v.bounds.midX,y:v.bounds.midY),to:w)
        guard w.hitTest(p,with:nil)===v else {return nil}
        let nx=p.x/w.bounds.width,ny=p.y/w.bounds.height
        guard (0.35...0.65).contains(nx),(0.3...0.7).contains(ny) else {return nil}
        return CGPoint(x:nx,y:ny)
    }
    func received(at p:CGPoint,for view:FlightTarget,began:TimeInterval) {
        guard view===target,armed,!touched,began>=issued,began<=now,let expected,let point=center(),
              point==expected, now-issued<6,now>=issued,
              abs(p.x-view.bounds.midX)<12,abs(p.y-view.bounds.midY)<12 else {return}
        mark("target-received-touch");touched=true;armed=false
    }
    func test(){
        guard !busy,!pairing,paired,center() != nil else {
            if !busy && !pairing {title="Show the target";info="Leave the blue target visible and try again."}
            return
        }
        busy=true;hit=false;touched=false;armed=false;fault=nil;title="Preparing";info="Stay in Mobile Dive."
        events=[]
        mark("test-requested")
        task=Task { [self] in
            let path=FlightPath()
            path.mark("tap-test")
            tunnel=RecoveryTunnel()
            let connector=FlightConnector(route:tunnel,driver:FlightDriver(),path:path,host:.init(
                check:{try Task.checkCancellation()},
                waitActive:{try await self.waitActive($0)},
                say:{self.info=$0},
                renewed:{self.tunnel=$0;self.run=$1}))
            var result="Test stopped",detail="Keep Mobile Dive visible and try again."
            var routeStarted=false,problem:FlightFault?
            do {
                let pairing=try PairStore.read()
                try await tunnel.start(service:FlightPort.remembered() ?? FlightPort.usual)
                routeStarted=true
                mark("route-active")
                try await waitActive(4)
                guard center() != nil else {throw FlightFault.panelOpen}
                run=connector.driver;title="Connecting";info="Keep the phone upright."
                try await connector.open(pairing)
                let connection=connector.driver
                if let pose=await connection.readPose(),pose.folds {path.fact("Screens",pose.note)}
                try Task.checkCancellation()
                repairSuggested=false
                mark("paired-service-ready")
                title="Testing";info="Don’t touch the target."
                try await Task.sleep(for:.milliseconds(450))
                guard let point=center() else {throw FlightFault.panelOpen}
                expected=point;issued=now;armed=true
                mark("sent-once")
                let watchdog=Task { [weak self] in
                    do {try await Task.sleep(for:.seconds(6))} catch {return}
                    if self?.run===connection {connection.stop();self?.armed=false}
                }
                let receipt=await connection.tapTarget(point)
                watchdog.cancel()
                try Task.checkCancellation()
                mark(receipt.event)
                path.mark(receipt.event)
                // UIKit may dispatch touchUp after the background call returns.
                let deadline=min(issued+6,now+0.65)
                while !touched && now<deadline {try await Task.sleep(for:.milliseconds(20))}
                try Task.checkCancellation()
                guard center()==point else {throw FlightFault.panelOpen}
                if receipt.verified(touched:touched,elapsed:now-issued) {
                    hit=true
                    result="Touch verified";detail="One tap landed on the target."
                    mark("passed")
                } else {
                    result=touched ? "Touch detected":"No verified tap"
                    if touched {detail="The button responded without a timely confirmation. No retry."}
                    else if receipt == .accepted {detail="iOS accepted the tap, but the button didn’t receive it. Close anything covering the target and test again."}
                    else {
                        // The link works, so an unsent tap points at missing
                        // or half-started developer support.
                        let support=await connection.support()
                        path.mark("support-\(support)")
                        if support == .developerDisabled {problem = .developerMode}
                        detail="Controls connected, but iOS didn’t confirm a tap. Go back and choose Check connection to finish setup."
                    }
                    mark("no-confirmation")
                }
            } catch is CancellationError {mark("cancelled")}
              catch {mark("setup-stopped");problem=(error as? FlightFault) ?? .internalProblem}
            armed=false;expected=nil;connector.driver.stop()
            await connector.driver.close()
            run=nil
            let off=await Task { @MainActor in await connector.route.close() }.value
            mark(off ? (routeStarted ? "route-off":"route-not-started"):"check-vpn")
            path.mark(off ? "closed":"vpn-check")
            if !off {problem = .vpnStop}
            if let problem {fail(problem,path:path)}
            else {title=result;info=detail+(routeStarted && !connector.route.shared ? " Local VPN off.":"")}
            path.close()
            busy=false;task=nil
        }
    }
    private func waitActive(_ limit:Double) async throws {
        var gate=StartGate()
        let end=now+limit
        while now<end {
            try Task.checkCancellation()
            if gate.sample(active:UIApplication.shared.applicationState == .active,at:now) {return}
            try await Task.sleep(for:.milliseconds(60))
        }
        throw FlightFault.panelOpen
    }
}

final class FlightTarget:UIControl {
    weak var model:FlightModel?
    private weak var contact:UITouch?
    private var began:TimeInterval=0
    override func beginTracking(_ touch:UITouch,with event:UIEvent?)->Bool {
        guard model?.armed==true,event?.type == .touches,touch.view===self,
              super.beginTracking(touch,with:event) else {return false}
        contact=touch
        began=ProcessInfo.processInfo.systemUptime
        return true
    }
    override func cancelTracking(with event:UIEvent?) {
        contact=nil
        super.cancelTracking(with:event)
    }
    override func endTracking(_ touch:UITouch?,with event:UIEvent?) {
        defer {contact=nil}
        super.endTracking(touch,with:event)
        guard let touch,contact===touch,let event,event.type == .touches,touch.phase == .ended,touch.view===self else {return}
        model?.received(at:touch.location(in:self),for:self,began:began)
    }
}
