import SwiftUI
import UIKit
import Combine
import AVFAudio

/// The phone owns all stages. No remote input is accepted until the owner
/// has shared both tracks and iOS has finished switching to the Home Screen.
@MainActor final class FlightLive: ObservableObject {
    let account=GlideAccount()
    private let notices = SessionNotices.local()
    @Published private(set) var signedIn=false
    @Published private(set) var signingIn=false
    @Published private(set) var phase=SoloPhase.idle
    @Published private(set) var error:String?
    @Published private(set) var status=""
    @Published private(set) var level:Float=0
    @Published private(set) var lastAnswer:String?
    @Published private(set) var activeSeconds=0
    @Published private(set) var events=0
    @Published private(set) var checking=false
    @Published private(set) var checked=false
    @Published private(set) var supportStep:SupportStep = .idle
    @Published private(set) var readyForLogin=false
    @Published private(set) var needsPairing=false
    @Published private(set) var installedHere=false
    private var preparing=false
    private var link:FlightPath?
    private var restoreData=false
    private var ticket=UUID()
    private var driver:FlightDriver?
    private var tunnel:RecoveryTunnel?
    private var capture:PhoneCapture?
    private var session:PhoneSession?
    private var auth:Task<Void,Never>?
    private var call:Task<Void,Never>?
    private var monitor:Task<Void,Never>?
    private var watchdog:Task<Void,Never>?
    private var launched=0.0, started=0.0, lastContext=0.0,changed=0.0
    private var lastAudit=0.0
    private var pid:Int32=0
    private var revision:UInt64=0
    private var pending=false
    private var recovery=ControlRecovery()
    private var recoveryCount=0
    private var retiredReads=[String:Int]()
    private var frames=0, rejected=0, taps=0, switches=0
    private var latencies=[Int]()
    private var now:TimeInterval {ProcessInfo.processInfo.systemUptime}
    private var app:UIApplication {UIApplication.shared}
    private var knownPhase="idle"
    private let unavailable="Couldn’t verify the active screen. Keep the phone unlocked and try again."
    init(){signedIn=account.signedIn}
    func foreground(){
        if phase == .live {stop();return}
        guard phase == .idle,!signingIn else {return}
        account.restoreIfNeeded();signedIn=account.signedIn
    }
    func dismissError(){error=nil;status="";checked=false}
    func pairingChanged(){
        guard phase == .idle else {return}
        needsPairing=false;installedHere=false;checked=false;readyForLogin=false;supportStep = .idle;error=nil
    }
    func signIn(){
        guard phase == .idle,!signedIn,!signingIn else {return}
        signingIn=true;dismissError()
        auth=Task{
            defer {signingIn=false;signedIn=account.signedIn;auth=nil}
            do { try await account.browserLogin() }
            catch is CancellationError {}
            catch { self.error=(error as? GlideError)?.message ?? "Couldn’t sign in. Please try again." }
        }
    }
    func cancelSignIn(){auth?.cancel()}
    func signOut(){
        guard !signingIn,phase == .idle else {return}
        do {try account.logout();signedIn=false;lastAnswer=nil;dismissError()}
        catch {self.error="Unlock your phone and try again."}
    }

    // Fixed milestones and counts only. Never store a frame, app name,
    // search string, credential, answer, service message or pairing data.
    private func audit(_ code:String){
        knownPhase=code
        let times=latencies.sorted()
        let readFailures=retiredReads.merging(driver?.readFailures ?? [:],uniquingKeysWith:+)
        let report:[String:Any]=["lookups":readFailures,"reconnections":recoveryCount,"commands":session?.counters ?? [:],"phase":code,"events":events,"taps":taps,"navigation":switches,
            "frames":frames,"mic":session?.input.deliveredFrames ?? 0,"dropped":session?.input.droppedFrames ?? 0,
            "rejected":rejected,"seconds":activeSeconds,"views":Int(revision),
            "medianTapMS":times.isEmpty ? 0:times[times.count/2],"updated":Int(Date().timeIntervalSince1970)]
        if let d=try? JSONSerialization.data(withJSONObject:report,options:[.sortedKeys]) {
            try? d.write(to:URL.documentsDirectory.appending(path:"flight-live.json"),options:[.atomic,.completeFileProtection])
        }
    }
    func start(){
        guard signedIn,phase == .idle,!signingIn,app.applicationState == .active,app.isProtectedDataAvailable else {return}
        guard PairStore.present else {error="Pair this iPhone in Settings first.";return}
        guard AVAudioApplication.shared.recordPermission != .denied else {error="Allow the microphone in Settings.";return}
        begin(test:false)
    }
    func checkConnection(){
        guard phase == .idle,!signingIn,app.applicationState == .active,app.isProtectedDataAvailable,PairStore.present else {return}
        begin(test:true)
    }
    func prepareControls(){
        guard supportStep == .offer,phase == .idle,!signingIn,
              app.applicationState == .active,app.isProtectedDataAvailable,PairStore.present else {return}
        begin(test:true,prepare:true)
    }
    private func begin(test:Bool,prepare:Bool=false){
        let id=UUID(),route=RecoveryTunnel(),control=FlightDriver(),path=FlightPath()
        ticket=id;tunnel=route;driver=control;link=path
        checking=test;checked=false;restoreData=false
        preparing=prepare;installedHere=false
        if test {readyForLogin=false}
        supportStep = prepare ? .checking : .idle
        path.mark(prepare ? "prepare" : (test ? "check":"start"))
        phase = .waking;status="Starting the local connection…";error=nil;lastAnswer=nil
        retiredReads.removeAll();recoveryCount=0
        pending=false;taps=0;events=0;switches=0;frames=0;rejected=0;latencies=[];activeSeconds=0
        launched=now;started=0;lastContext=0;lastAudit=0;revision=0;pid=0
        audit("opening")
        watchdog=Task{[weak self] in
            while !Task.isCancelled {
                do{try await Task.sleep(for:.milliseconds(180))}catch{return}
                guard let self,self.ticket==id else {return}
                self.tick(id)
            }
        }
        call=Task{
            do {
                if !test {
                    await SessionNotices.requestIfNeeded()
                    try check(id)
                    try await waitActive(id,limit:8)
                }
                let data=try PairStore.read()
                path.mark("route-start")
                try await route.start()
                try check(id)
                path.mark("route-up")
                try await waitActive(id,limit:6)
                try await openLocal(data,id:id,route:route,control:control,path:path)
                try check(id)
                guard app.applicationState == .active else {throw CancellationError()}
                if test {
                    checked=true;readyForLogin=true
                    finish(nil,code:"check-passed")
                } else {
                    guard signedIn else {throw CancellationError()}
                    path.mark("picker")
                    present(id)
                }
            } catch is CancellationError {if ticket==id {stop()}}
            catch let issue as SupportIssue {
                guard ticket==id else {return}
                readyForLogin=false
                if issue == .offer {
                    supportStep = .offer
                    finish(nil,code:"setup-needed")
                } else {
                    finish(issue.message,code:"setup-stopped")
                }
            }
            catch {if ticket==id {finish(readable(error),code:preparing ? "setup-stopped" : (knownPhase=="connected" ? "context-unavailable":"connection-failed"))}}
        }
    }

    private func openLocal(_ data:Data,id:UUID,route:RecoveryTunnel,control:FlightDriver,path:FlightPath,afterInstall:Bool=false) async throws {
        if preparing && path.kind != .wifi {throw SupportIssue.wifi}
        func attempt() async throws -> FlightOpening {
            try check(id)
            guard route.connected else {path.mark("route-down");throw RecoveryError.vpn}
            guard app.applicationState == .active else {throw CancellationError()}
            path.mark("opening")
            let result=await control.open(data)
            try check(id)
            let mask=await route.progress()
            try check(id)
            path.mark(result.rawValue,mask)
            return result
        }
        var outcome=try await attempt()
        if outcome.canRetry {
            status="Waiting for iPhone controls…"
            try await Task.sleep(for:.milliseconds(850))
            try await waitActive(id,limit:6)
            outcome=try await attempt()
        }
        // Only a pre-verification transport failure is eligible. The owner
        // changes radio state in Control Center. Flight never changes settings.
        if !preparing && outcome.canRetry && path.kind == .cellular {
            path.mark("waiting-off")
            status="In Control Center, turn Cellular Data off briefly, then close Control Center. You can cancel instead."
            try await waitPath(id,path:path,online:false)
            restoreData=path.kind == .offline
            status="Checking iPhone controls…"
            path.mark("retry-after-change")
            try await Task.sleep(for:.milliseconds(850))
            try await waitActive(id,limit:6)
            outcome=try await attempt()
            if outcome.canRetry {
                try await Task.sleep(for:.seconds(1))
                try await waitActive(id,limit:6)
                outcome=try await attempt()
            }
        }
        if outcome == .pairing {
            readyForLogin=false;needsPairing=true
            path.mark("pairing-rejected")
        }
        guard outcome == .ready else {throw GlideError(outcome.message)}
        needsPairing=false
        audit("connected")
        status="Checking controls…"
        guard try await verifySupport(id,data:data,route:route,control:control,path:path,afterInstall:afterInstall) else {return}
        try await verifyFront(id,control:control,path:path)
        if restoreData {
            path.mark("waiting-on")
            status="Controls connected. Turn Cellular Data back on in Control Center, then return here."
            try await waitPath(id,path:path,online:true)
            restoreData=false
            status="Verifying the connection…"
            try await waitActive(id,limit:6)
            guard route.connected else {path.mark("route-down");throw RecoveryError.vpn}
            try await verifyFront(id,control:control,path:path)
            path.mark("restored")
        }
    }

    // Production preflight, setup and local checks all use the same verified
    // link. An install is allowed only on the dedicated consent action.
    private func verifySupport(_ id:UUID, data:Data, route:RecoveryTunnel, control:FlightDriver,
                               path:FlightPath, afterInstall:Bool) async throws -> Bool {
        try check(id)
        let state=await control.support()
        try check(id)
        switch state {
        case .ready:
            path.mark("services-ready")
            if checking {
                // A pre-existing setup can use a legacy mount. A fresh
                // Cryptex installation must also appear in the new inventory.
                let installed=await control.installedImageStatus()
                try check(id)
                path.mark(installed == 1 ? "image-present" : (installed == 2 ? "image-other":"inventory-unavailable"))
                if afterInstall && installed != 1 {throw SupportIssue.verify}
            }
            if !preparing { supportStep = .idle }
            return true
        case .missing:
            path.mark("image-missing")
            guard !afterInstall else {throw SupportIssue.verify}
            guard checking && supportStep == .checking else {throw SupportIssue.offer}
        case .alreadyInstalled:
            path.mark("image-existing")
            throw afterInstall ? SupportIssue.verify : SupportIssue.existing
        case .inventory, .noMounter, .legacyInventory, .partial, .developerUnknown, .developerDisabled:
            switch state {
            case .inventory: path.mark("cryptex-unavailable")
            case .noMounter: path.mark("mounter-missing")
            case .legacyInventory: path.mark("legacy-unavailable")
            case .partial: path.mark("partial-services")
            case .developerDisabled: path.mark("developer-disabled")
            default: path.mark("developer-unknown")
            }
            if afterInstall {throw SupportIssue.verify}
            throw state == .developerDisabled ? SupportIssue.developerDisabled : SupportIssue.mountCheck
        case .unknown:
            path.mark("image-unknown")
            throw afterInstall ? SupportIssue.verify : SupportIssue.service
        }

        try await installImage(id,route:route,control:control,path:path)
        try check(id)
        supportStep = .verifying
        path.mark("refresh-services")
        // Service discovery was captured when the first connection opened.
        // The local VPN also pins one follow-up port, so recreate both.
        var previous=control
        var priorRoute=route
        for delay in [2200,3500] {
            await previous.close()
            try check(id)
            guard await priorRoute.close() else {throw RecoveryError.vpnStop}
            try check(id)
            try await Task.sleep(for:.milliseconds(delay))
            try await waitActive(id,limit:6)
            guard path.kind == .wifi else {throw SupportIssue.wifi}
            let next=FlightDriver(), local=RecoveryTunnel()
            driver=next;tunnel=local
            try await local.start()
            try check(id)
            try await waitActive(id,limit:6)
            do {
                try await openLocal(data,id:id,route:local,control:next,path:path,afterInstall:true)
                if !installedHere {path.mark("verified-after-refresh")}
                return false
            } catch SupportIssue.verify where delay == 2200 {
                // Some developer services register later than the image.
                // This is only a second inventory check, never another write.
                path.mark("wait-for-services")
                previous=next;priorRoute=local
            }
        }
        throw SupportIssue.verify
    }

    private func installImage(_ id:UUID, route:RecoveryTunnel, control:FlightDriver, path:FlightPath) async throws {
        func allowed() throws {
            try check(id)
            guard app.applicationState == .active, route.connected else {throw SupportIssue.interrupted}
            guard path.kind == .wifi else {throw SupportIssue.wifi}
        }
        try allowed()
        path.mark("image-download")
        supportStep = .downloading(0)
        let folder:URL
        do {
            folder=try await FlightAssets.prepare { [weak self] percent in
                Task { @MainActor [weak self] in
                    guard let self,self.ticket==id,case .downloading(let last)=self.supportStep,
                          (last...100).contains(percent) else {return}
                    self.supportStep = .downloading(percent)
                }
            }
        } catch is CancellationError {throw CancellationError()}
        catch {path.mark("download-failed");throw GlideError(error.localizedDescription)}
        defer {try? FileManager.default.removeItem(at:folder)}
        try allowed()
        path.mark("image-verified")
        supportStep = .signing
        guard let request=await control.appleRequest(folder) else {throw SupportIssue.authorization}
        try allowed()
        let signature:Data
        do {signature=try await FlightAssets.ticket(for:request)}
        catch is CancellationError {throw CancellationError()}
        catch {path.mark("ticket-failed");throw GlideError(error.localizedDescription)}
        try allowed()
        path.mark("image-install")
        supportStep = .installing
        let installed=await control.installSupport(folder,ticket:signature)
        try check(id)
        switch installed {
        case 1: installedHere=true;path.mark("image-confirmed")
        case 2: path.mark("image-arrived-elsewhere")
        default:
            // The service can restart as the new image becomes available.
            // Reopen once for a read-only check. Never resend the installation.
            path.mark("image-unconfirmed")
            let label:String
            switch installed {
            case -1: label="install-guard"
            case -2: label="install-connection"
            case -3: label="install-header"
            case -4: label="install-payload"
            case -5: label="install-interrupted"
            case -6: label="install-declined"
            case -7: label="inventory-pending"
            default: label="install-unknown"
            }
            path.mark(label)
            if installed == -1 {throw SupportIssue.install}
        }
    }

    private func verifyFront(_ id:UUID,control:FlightDriver,path:FlightPath) async throws {
        try check(id)
        let front=await control.current(budget:3800)
        try check(id)
        guard let front,front.valid,front.pid==ProcessInfo.processInfo.processIdentifier else {
            path.mark("context-failed");throw GlideError(unavailable)
        }
        path.mark("front")
    }

    private func waitPath(_ id:UUID,path:FlightPath,online:Bool) async throws {
        let deadline=now+32
        var gate=StartGate()
        while now<deadline {
            try check(id)
            let changed=online ? path.kind == .wifi || path.kind == .cellular :
                                  path.kind == .offline || path.kind == .wifi
            if gate.sample(active:changed && app.applicationState == .active,at:now){return}
            try await Task.sleep(for:.milliseconds(120))
        }
        path.mark("change-timeout")
        throw GlideError("Network change timed out. Try again when ready.")
    }
    private func readable(_ e:Error)->String {
        (e as? GlideError)?.message ?? (e as? RecoveryError)?.localizedDescription ?? "The connection closed. Please try again."
    }
    private func check(_ id:UUID)throws {
        try Task.checkCancellation()
        guard ticket==id,app.isProtectedDataAvailable else {throw CancellationError()}
    }
    private func waitActive(_ id:UUID,limit:Double)async throws{
        var gate=StartGate()
        let end=now+limit
        while now<end {
            try check(id)
            if gate.sample(active:app.applicationState == .active,at:now){return}
            try await Task.sleep(for:.milliseconds(75))
        }
        throw GlideError("Close the system panel and try again.")
    }
    private func present(_ id:UUID){
        let service=PhoneSession()
        let screen=PhoneCapture{[weak input=service.input] data in input?.pushPCM(data)}
        session=service;capture=screen;phase = .sharing;status=""
        screen.onEnd={ [weak self] failure in
            guard let self,self.ticket==id else {return}
            self.finish(failure,code:failure==nil ? "share-ended":"capture-error")
        }
        screen.onReady={ [weak self,weak service,weak screen] in
            guard let self,self.ticket==id,let service,let screen else {return}
            self.phase = .connecting;self.status="Tap outside the sharing panel to continue."
            self.audit("sharing")
            self.call=Task{
                do {
                    try await self.waitActive(id,limit:36)
                    try self.check(id)
                    guard let control=self.driver,let path=self.link,self.tunnel?.connected==true else {throw RecoveryError.vpn}
                    try await self.verifyFront(id,control:control,path:path)
                    guard self.app.applicationState == .active else {throw CancellationError()}
                    path.mark("pre-service")
                    self.status="Keep Mobile Dive open."
                    self.audit("connecting")
                    try await service.connect(account:self.account,capture:screen)
                } catch is CancellationError {if self.ticket==id {self.stop()}}
                catch {if self.ticket==id {self.finish(self.readable(error),code:self.knownPhase=="opening-home" ? "home-failed":"service-failed")}}
            }
        }
        service.valid={ [weak self] in self?.mediaReady(id)==true }
        service.onAnswer={ [weak self] value in
            guard let self,self.ticket==id else {return}
            self.lastAnswer=value
            self.notices.answer(value)
        }
        service.onStep={ [weak self] event in
            guard let self,self.ticket==id,!self.recovery.paused else {return}
            switch event {
            case .failed:break
            case .success:self.notices.recovered()
            case .review:self.notices.issue("Skydive needs your attention. Check the current screen.")
            }
        }
        service.onFrame={ [weak self] in if self?.ticket==id {self?.frames+=1} }
        service.onError={ [weak self] reason in if self?.ticket==id {self?.finish(reason,code:"service-end")} }
        service.onConnected={ [weak self] in
            guard let self else {throw CancellationError()}
            try await self.home(id)
        }
        service.perform={ [weak self] action in
            guard let self else {throw CancellationError()}
            return try await self.deliver(action,id:id)
        }
        audit("picker")
        screen.present()
    }
    private func home(_ id:UUID)async throws {
        try check(id)
        guard let driver,let capture,let session,phase == .connecting else {throw CancellationError()}
        if app.applicationState != .active {try await waitActive(id,limit:6)}
        guard capture.latestFrame != nil,now-capture.lastAudioAt<2 else {throw GlideError("Share your whole screen with the microphone on.")}
        audit("opening-home")
        let departed=now
        guard await driver.issueHomeFromFlight(before:now+1.4) == .sent else {throw GlideError("Couldn’t return to Home. Check the local connection.")}
        try check(id)
        let end=now+6
        try await Task.sleep(for:.milliseconds(600))
        while now<end {
            try await Task.sleep(for:.milliseconds(120))
            try check(id)
            if app.applicationState == .background,now-departed>0.55,
               let front=await driver.current(),front.valid,let top=front.pid,
               top != ProcessInfo.processInfo.processIdentifier, capture.lastFrameAt>departed,
               capture.latestFrame != nil,now-capture.lastAudioAt<1.6 {
                try check(id)
                recovery.restored();recoveryCount=0
                pid=top;revision=1;changed=departed;lastContext=now;started=now
                phase = .live;status=""
                session.changeView(revision,after:departed)
                session.arm()
                audit("live")
                supervise(id)
                return
            }
        }
        throw GlideError("Home didn’t finish opening. Leave the phone unlocked and try again.")
    }
    private func ready(_ id:UUID)->Bool {
        mediaReady(id) && !recovery.paused && now-lastContext<ControlRecovery.expiry
    }
    private func mediaReady(_ id:UUID)->Bool {
        guard ticket==id,phase == .live,app.applicationState == .background,app.isProtectedDataAvailable,
              let capture,capture.latestFrame != nil,now-capture.lastAudioAt<2 else {return false}
        return true
    }
    private func adopt(_ front:FlightScene,since start:Double,force:Bool=false) {
        guard let top=front.pid,top>0 else {return}
        lastContext=now
        if top != pid || force {
            pid=top;revision &+= 1;changed=start
            session?.changeView(revision,after:start)
        }
    }
    private func supervise(_ id:UUID) {
        monitor=Task { [weak self] in
            while !Task.isCancelled {
                do {try await Task.sleep(for:.milliseconds(550))}catch{return}
                guard let self,self.ticket==id,self.phase == .live,let driver=self.driver else {return}
                guard !self.pending else {continue}
                let previous=self.lastContext
                let wasPaused=self.recovery.paused
                let action=self.recovery.step(at:self.now,lastValid:previous)
                if !wasPaused && self.recovery.paused {
                    self.session?.fence()
                    self.recoveryCount+=1
                    self.notices.recovered()
                    self.notices.stalled()
                    self.audit("recovering")
                }
                let front:FlightScene?
                switch action {
                case .poll:front=await driver.current()
                case .reopenContext:front=await driver.reopenContext()
                case .replaceDriver:front=await self.replaceDriver(id,old:driver)
                }
                guard self.ticket==id,!self.pending,self.lastContext==previous else {continue}
                if let front,front.valid {
                    let resumed=self.recovery.paused || self.now-previous>=ControlRecovery.expiry
                    if self.recovery.paused {
                        self.notices.recovered()
                    }
                    self.recovery.restored()
                    self.adopt(front,since:previous,force:resumed)
                }
            }
        }
    }

    /// Reuse only the already approved, still-connected local route. Never
    /// request pairing, start a new VPN or replay an action in the background.
    private func replaceDriver(_ id:UUID,old:FlightDriver) async ->FlightScene? {
        guard tunnel?.connected==true,let data=try? PairStore.read() else {return nil}
        let replacement=FlightDriver()
        guard await replacement.open(data) == .ready,
              ticket==id,!Task.isCancelled,let front=await replacement.current(budget:2000),
              front.valid,ticket==id,phase == .live,driver===old,!Task.isCancelled else {
            await replacement.close()
            return nil
        }
        retiredReads.merge(old.readFailures,uniquingKeysWith:+)
        driver=replacement
        await old.close()
        return front
    }
    private func tick(_ id:UUID){
        if !app.isProtectedDataAvailable {stop();return}
        if let capture {level=capture.level}
        if phase != .live {
            if now-launched >= (preparing ? 230 : 95) {finish("Setup timed out. Start again.",code:"timeout")}
            return
        }
        activeSeconds=Int(now-started)
        if activeSeconds>=600 {finish(nil,code:"time-limit");return}
        if let capture,now-capture.lastAudioAt>4 {finish("Phone audio stopped. Start again.",code:"audio-stopped");return}
        if activeSeconds>8 && (frames==0 || session?.input.deliveredFrames==0) {
            finish("The screen or microphone isn’t reaching Skydive.",code:"no-media");return
        }
        if now-lastAudit>3 {audit("live");lastAudit=now}
    }

    private func deliver(_ command:Gesture,id:UUID) async throws ->Bool {
        guard ticket==id else {return false}
        guard ready(id),!pending,FlightPolicy.supports(command),let driver,let capture,
              let frame=capture.latestFrame,let service=session,service.alive else {rejected+=1;return false}
        pending=true
        defer {if self.ticket==id {pending=false}}
        let origin=now,top=pid,view=revision
        guard ScreenFrame.hasContrast(frame) else {rejected+=1;return false}
        let requested:String?
        if case let .open(name)=command {
            requested=await driver.resolve(name)
            try check(id)
            guard requested != nil else {rejected+=1;return false}
        } else {requested=nil}
        try check(id)
        // issue() verifies the current foreground PID on the serial
        // driver queue immediately before sending the input.
        let deadline=origin+(command.navigation ? 4.5:1.55)
        guard now<deadline,ready(id),revision==view,pid==top,service.alive else {rejected+=1;return false}
        let sent=await driver.issue(command,app:requested,expected:top,before:deadline)
        try check(id)
        switch sent {
        case .uncertain, .changed:
            rejected+=1
            if let actual=await driver.current(),actual.valid {
                try check(id)
                adopt(actual,since:origin,force:true)
            }
            return false
        case .sent:break
        }
        events+=1
        if case .tap=command {taps+=1;latencies.append(Int(1000*(now-origin)))}
        // The driver just verified the PID. The monitor and the next
        // input will independently detect any subsequent foreground change.
        lastContext=now
        guard command.navigation else {return true}
        switches+=1
        service.fence()
        // Accept the first actual transition instead of sleeping on every launch.
        // Spotlight and the app switcher can remain in the same process.
        for poll in 0..<9 {
            let next=await driver.current()
            try check(id)
            if let next,next.valid {
                if next.pid != top || capture.lastFrameAt > origin || poll == 8 {
                    adopt(next,since:origin,force:true)
                    return true
                }
            }
            if now>=deadline {break}
            try await Task.sleep(for:.milliseconds(45))
        }
        service.fence()
        return true
    }
    func stop(){finish(nil,code:"stopped")}
    private func finish(_ reason:String?,code:String){
        guard phase != .idle && phase != .stopping else {return}
        if !checking {
            let message = code=="time-limit" ? "The ten-minute session ended." : reason
            notices.finish(message)
        }
        ticket=UUID()
        phase = .stopping
        let path=link
        path?.mark(code)
        let restore=restoreData || (path?.kind == .offline && status.contains("Cellular Data"))
        let oldDriver=driver,route=tunnel,screen=capture
        status="";oldDriver?.stop()
        retiredReads.merge(oldDriver?.readFailures ?? [:],uniquingKeysWith:+)
        driver=nil;tunnel=nil;capture=nil
        call?.cancel();monitor?.cancel();watchdog?.cancel()
        call=nil;monitor=nil;watchdog=nil
        audit(code)
        session?.close();session=nil
        screen?.onReady=nil;screen?.onEnd=nil
        let grace=app.beginBackgroundTask(withName:"Close local control")
        Task { @MainActor in
            await screen?.stop()
            await oldDriver?.close()
            let off=await route?.close() ?? true
            path?.mark(off ? "closed":"vpn-check")
            path?.close()
            link=nil;checking=false;preparing=false
            if supportStep != .offer {supportStep = .idle}
            if grace != .invalid {app.endBackgroundTask(grace)}
            level=0;pending=false;phase = .idle;signedIn=account.signedIn
            if !off {audit("vpn-check");error=RecoveryError.vpnStop.localizedDescription}
            else {error=reason}
            if restore && path?.kind != .cellular {
                error="Turn Cellular Data back on. " + (error ?? "Check stopped.")
            }
            if error != nil {lastAnswer=nil;checked=false}
            if !off {supportStep = .idle;readyForLogin=false}
        }
    }
}
