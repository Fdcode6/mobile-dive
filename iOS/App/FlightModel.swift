import Foundation
import SwiftUI
import Security
import UIKit

enum RecoveryError:LocalizedError {
    case busy, vpnStop, approval, vpn, pairing, cancelled
    var errorDescription:String? {
        switch self {
        case .busy:return "Wait for the last test to finish."
        case .vpnStop:return "Check that Mobile Dive Local is off in VPN settings."
        case .approval:return "Approve Mobile Dive Local in iPhone Settings to continue."
        case .vpn:return "The local route could not start. Check Wi-Fi and other VPNs."
        case .pairing:return "Couldn’t load this phone’s pairing. Try pairing again."
        case .cancelled:return "Test stopped. Keep Mobile Dive open and unlocked."
        }
    }
}

enum PairStore {
    static let query:[String:Any]=[kSecClass as String:kSecClassGenericPassword,
        kSecAttrService as String:"local.divelab.diveflight.pairing",
        kSecAttrAccount as String:"local",kSecAttrSynchronizable as String:false]
    static var present:Bool { SecItemCopyMatching(query as CFDictionary,nil)==errSecSuccess }
    static func save(_ bytes:Data)throws {
        guard !bytes.isEmpty, bytes.count<65536 else {throw RecoveryError.pairing}
        let data:[String:Any]=[kSecValueData as String:bytes,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var code=SecItemUpdate(query as CFDictionary,data as CFDictionary)
        if code==errSecItemNotFound {code=SecItemAdd(query.merging(data){_,n in n} as CFDictionary,nil)}
        guard code==errSecSuccess else {throw RecoveryError.pairing}
    }
    static func read()throws->Data {
        var q=query; q[kSecReturnData as String]=true
        var obj:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&obj)==errSecSuccess,let bytes=obj as? Data,!bytes.isEmpty else {throw RecoveryError.pairing}
        return bytes
    }
    static func clear()throws {
        let code=SecItemDelete(query as CFDictionary)
        guard code==errSecSuccess || code==errSecItemNotFound else {throw RecoveryError.pairing}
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
    private(set) var opening = FlightOpening.unknown
    func connect(_ data:Data)->Bool {
        var error:UnsafeMutablePointer<CChar>?
        defer {if let error {rr_string_free(error)}}
        device=data.withUnsafeBytes { raw in
            rr_device_open("10.7.0.1",49152,raw.bindMemory(to:UInt8.self).baseAddress,raw.count,&error)
        }
        guard let device else {
            opening = error.map { FlightOpening.classify(String(cString:$0)) } ?? .unknown
            return false
        }
        opening = .ready
        rr_device_stop_at(device,stop)
        rr_device_bare_inputs(device,true)
        return true
    }
    func send(_ point:CGPoint)->TapReceipt {
        guard let device,(0.35...0.65).contains(point.x),(0.3...0.7).contains(point.y) else {return .failed}
        return TapReceipt.consume(rr_device_tap(device,point.x,point.y)) {rr_string_free($0)}
    }
    func close() {
        if let device {rr_device_close(device);self.device=nil}
    }
    func offMain<T:Sendable>(_ work:@escaping @Sendable ()->T)async->T{
        await withCheckedContinuation { callback in
            let t=Thread {callback.resume(returning:work())}
            t.stackSize=8*1024*1024
            t.name="Mobile Dive local check";t.start()
        }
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
    private var pending:SelfPair?
    private let tunnel=RecoveryTunnel()
    private var run:TestRun?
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
        hit=false;pairing=true;title="Preparing";info="Allow Local Network if asked."
        let request=SelfPair()
        pending=request
        events=[];mark("pair-started")
        request.onPublished={ [weak self] in
            self?.title="Choose Mobile Dive"
            self?.info="Open Settings → Privacy & Security → Developer Mode. Choose Mobile Dive, approve the pairing and come back."
            self?.mark("advertised")
        }
        request.start { [weak self] result in
            guard let self else {return}
            self.pending=nil;self.pairing=false
            do {
                try PairStore.save(result.get())
                self.paired=true;self.repairSuggested=false;self.pairingRevision &+= 1; self.title="Paired";self.info=""
                self.mark("paired")
            } catch {
                self.title="Pairing stopped";self.info=error.localizedDescription
                self.mark("pair-failed")
            }
        }
    }
    func forget() {
        guard !busy,!pairing else {return}
        busy=true
        Task {
            defer {busy=false}
            do {
                try await tunnel.remove();try PairStore.clear()
                paired=false;repairSuggested=false;hit=false;title="Pairing removed";info="Remove Mobile Dive in Developer Mode to revoke the iOS pairing too."
                mark("removed")
            } catch {title="Couldn’t remove pairing";info=error.localizedDescription}
        }
    }
    func stop() {
        pending?.cancel()
        run?.cancel()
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
              w.windowScene?.effectiveGeometry.interfaceOrientation == .portrait,w.bounds.height>w.bounds.width,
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
            if !busy && !pairing {title="Hold upright";info="Leave the target visible and try again."}
            return
        }
        busy=true;hit=false;touched=false;armed=false;title="Preparing";info="Stay in Mobile Dive."
        events=[]
        mark("test-requested")
        task=Task { [self] in
            let connection=TestRun()
            var result="Test stopped",detail="Try again on trusted Wi-Fi."
            var routeStarted=false,routeUnknown=false
            do {
                let pairing=try PairStore.read()
                try await tunnel.start()
                routeStarted=true
                mark("route-active")
                for _ in 0..<35 where UIApplication.shared.applicationState != .active {try await Task.sleep(for:.milliseconds(80))}
                try Task.checkCancellation()
                guard center() != nil else {throw RecoveryError.cancelled}
                run=connection; title="Connecting";info="Keep the phone upright."
                let ok=await connection.offMain { connection.connect(pairing) }
                try Task.checkCancellation()
                guard ok else {
                    if connection.opening == .pairing {repairSuggested=true}
                    mark("open-" + connection.opening.rawValue)
                    throw NSError(domain:"Flight",code:1,userInfo:[NSLocalizedDescriptionKey:connection.opening.message])
                }
                repairSuggested=false
                mark("paired-service-ready")
                title="Testing";info="Don’t touch the target."
                try await Task.sleep(for:.milliseconds(450))
                guard let point=center() else {throw RecoveryError.cancelled}
                expected=point;issued=now;armed=true
                mark("sent-once")
                let watchdog=Task { [weak self] in
                    do {try await Task.sleep(for:.seconds(6))} catch {return}
                    if self?.run===connection {connection.cancel();self?.armed=false}
                }
                let receipt=await connection.offMain {connection.send(point)}
                watchdog.cancel()
                try Task.checkCancellation()
                mark(receipt.event)
                // UIKit may dispatch touchUp after the background call returns.
                let deadline=min(issued+6,now+0.65)
                while !touched && now<deadline {try await Task.sleep(for:.milliseconds(20))}
                try Task.checkCancellation()
                guard center()==point else {throw RecoveryError.cancelled}
                if receipt.verified(touched:touched,elapsed:now-issued) {
                    hit=true
                    result="Touch verified";detail="One tap landed on the target."
                    mark("passed")
                } else {
                    result=touched ? "Touch detected":"No verified tap"
                    if touched {detail="The button responded without a timely confirmation. No retry."}
                    else if receipt == .accepted {detail="The request succeeded, but the button didn’t receive a tap."}
                    else {detail="The connection didn’t confirm a tap. No retry."}
                    mark("no-confirmation")
                }
            } catch is CancellationError {mark("cancelled");detail="Keep Mobile Dive visible and try again."}
              catch RecoveryError.vpnStop {mark("setup-stopped");routeUnknown=true}
              catch {mark("setup-stopped");detail=error.localizedDescription}
            armed=false;expected=nil;connection.cancel()
            await connection.offMain {connection.close()}
            run=nil
            let closed=await Task { @MainActor in await tunnel.close() }.value
            let off=closed && !routeUnknown
            mark(off ? (routeStarted ? "route-off":"route-not-started"):"check-vpn")
            title=off ? result:"Check VPN"
            info=off ? detail+(routeStarted ? " Local VPN off.":""):RecoveryError.vpnStop.localizedDescription
            busy=false;task=nil
        }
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
