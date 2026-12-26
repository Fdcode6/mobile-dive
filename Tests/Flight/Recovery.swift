// The script inserts the real monitoring and retry code into this controlled session.
import Foundation
enum State { case live, background, ready }
struct FakeApp {var applicationState=State.background;var isProtectedDataAvailable=true}
struct Capture {
    var latestFrame:Int?=1;var lastAudioAt=0.0
    var hasFrame:Bool { latestFrame != nil }
    var geometrySerial:UInt64=0
    var pose:ScreenPose?
    mutating func follow(_ next:ScreenPose){pose=next}
}
final class Report {
    var facts=[String](),marks=[String]()
    func fact(_ name:String,_ value:String){facts.append(value)}
    func mark(_ stage:String,note:String?=nil){marks.append(stage)}
}
@MainActor final class Route {var connected=true,renewals=0;func progress()async->Int{renewals+=1;return 0}}
struct Voice {var talking=false}
@MainActor final class Controls {var renewals=0;func publish(renewal:Bool){renewals+=1}}
enum PairStore {static func read()throws->Data{Data()}}
enum FlightPort {static let usual:UInt16=49152;static func remembered()->UInt16? {58104}}
class Feed {
    var revisions=0, fences=0, busyAt=0.0
    func fence(){fences+=1}
    func changeView(_ n:UInt64,after:Double){revisions+=1}
}
@MainActor final class FlightDriver {
    var readFailures=[String:Int]()
    var closed=false,failed=false,resets=0,prepared=0,asked=0
    var pose:ScreenPose?
    @discardableResult func readPose()async->ScreenPose? {asked+=1;return pose}
    let names:Int
    init(names:Int=7){self.names=names}
    func prepare()async{prepared+=1}
    func current(budget:Int=650)async->FlightScene?{failed ? nil:FlightScene(ok:true,pid:42)}
    func reopenContext()async->FlightScene? {resets+=1;return nil}
    func open(_ data:Data,port:UInt16)async->FlightAttempt {.at(.done,.none,port:port)}
    func close()async{closed=true}
}
@main @MainActor final class Trial {
    let ticket=UUID(),app=FakeApp()
    var phase=State.live,now=4.0,lastContext=0.0,changed=0.0,pid:Int32=42,revision:UInt64=1
    var capture:Capture?=Capture(),driver:FlightDriver?=FlightDriver(),tunnel:Route?=Route(),session:Feed?=Feed()
    var retiredReads=[String:Int](),link:Report?=Report()
    var lastApp:String?,outside:Int32=0,stranger:Int32?,stuck=false,switches=0
    var monitor:Task<Void,Never>?, working=false, pending=false,arriving=0.0,recovery=ControlRecovery(),recoveryCount=0,messages=[SessionNotices.Event]()
    lazy var notices=SessionNotices{self.messages.append($0)}
    var ask:Int?,voice=Voice(),controls=Controls(),level:Float=0,askedAt=0.0,renewedAt=0.0
    var userPaused=false,pausedAt=0.0
    func pause(){userPaused=true;pausedAt=now}
    /// The clock moves in steps, and says when the call paused from quiet.
    func quiet(from start:Double,to end:Double,_ each:(Double)->Void={_ in})->Double? {
        userPaused=false;pausedAt=0;askedAt=start;renewedAt=start
        for second in stride(from:start,through:end,by:1) {now=second;each(second);if forgotten() || userPaused {return second-start}}
        return nil
    }
    func audit(_ s:String){precondition(s=="recovering")}
    func advance(_ time:Double){now=time;capture?.lastAudioAt=time}
    static func main()async throws {
        let t=Trial(), old=t.driver!
        old.failed=true
        t.advance(4)
        t.supervise(t.ticket)
        defer {t.monitor?.cancel()}
        for _ in 0..<200 where old.resets<1 {try await Task.sleep(for:.milliseconds(25))}
        precondition(t.mediaReady(t.ticket) && t.ready(t.ticket) && !t.recovery.paused && old.resets==1)
        t.advance(7)
        for _ in 0..<200 where old.resets<2 {try await Task.sleep(for:.milliseconds(25))}
        precondition(t.mediaReady(t.ticket) && t.ready(t.ticket) && old.resets==2)
        precondition(t.recoveryCount==0 && t.session?.fences==0)
        t.advance(12)
        for _ in 0..<200 where t.driver===old || t.recovery.paused || t.driver?.prepared != 1 {try await Task.sleep(for:.milliseconds(25))}
        precondition(t.driver !== old && old.closed && t.driver?.prepared==1 && t.ready(t.ticket) && !t.ready(UUID()))
        precondition(t.recoveryCount==1 && t.session?.fences==1 && t.session?.revisions==1)
        precondition(t.messages.isEmpty)
        // An app that opens by itself starts a new view. One the session asked
        // for already did.
        t.adopt(FlightScene(ok:true,pid:50),since:12)
        precondition(t.pid==50 && t.revision==3 && t.session?.revisions==2)
        t.arriving=t.now+1
        t.adopt(FlightScene(ok:true,pid:51),since:12)
        precondition(t.pid==51 && t.revision==3 && t.session?.revisions==2)
        t.adopt(FlightScene(ok:true,pid:51),since:12)
        precondition(t.revision==3)
        // The app Skydive opened is forgotten once the owner opens another.
        // Coming to Mobile Dive to answer isn't that.
        let own=ProcessInfo.processInfo.processIdentifier
        t.arriving=0
        t.lastApp="a.b"
        t.adopt(FlightScene(ok:true,pid:own),since:12)
        t.adopt(FlightScene(ok:true,pid:51),since:12)
        precondition(t.lastApp=="a.b" && t.outside==51)
        t.adopt(FlightScene(ok:true,pid:52),since:12)
        t.adopt(FlightScene(ok:true,pid:own),since:12)
        precondition(t.lastApp==nil && t.outside==52)
        t.pid=52
        // A stale answer that stays after an app was opened is reported once.
        t.stranger=52;t.switches=1
        t.adopt(FlightScene(ok:true,pid:52),since:12)
        t.adopt(FlightScene(ok:true,pid:52),since:12)
        precondition(t.link?.marks==["front-stuck"])
        t.link?.marks=[];t.stranger=nil
        t.driver?.asked=0
        t.pid=42;t.revision=3
        // Other phones are never asked which screen is lit during a call.
        let phone=t.driver!
        let revisions=t.session!.revisions
        precondition(phone.asked==0 && t.link?.marks.isEmpty==true)
        // Opening an iPhone Duo follows the other screen and drops old steps.
        let outer=ScreenPose(id:1,width:1398,height:2034,turn:0,screens:2),inner=ScreenPose(id:2,width:1878,height:2670,turn:1,screens:2)
        t.capture?.pose=outer;phone.pose=outer
        for _ in 0..<200 where phone.asked<2 {try await Task.sleep(for:.milliseconds(25))}
        precondition(t.revision==3 && t.link?.marks.isEmpty==true)
        phone.pose=inner
        for _ in 0..<200 where t.capture?.pose != inner {try await Task.sleep(for:.milliseconds(25))}
        precondition(t.revision==4 && t.session?.revisions==revisions+1 && t.link?.marks==["fold"])
        precondition(t.link?.facts==["2 · using 2 · 1878x2670 turned 1"])
        // No answer keeps the screen known before.
        phone.pose=nil
        let asked=phone.asked
        for _ in 0..<200 where phone.asked<asked+2 {try await Task.sleep(for:.milliseconds(25))}
        precondition(t.capture?.pose==inner && t.revision==4)
        // Nothing asked for two minutes pauses a call; 30 minutes paused ends it.
        // Work, a question, an answer being read or the owner's voice keep it
        // active, and the local route keeps renewing every minute.
        t.monitor?.cancel()
        precondition(t.quiet(from:0,to:300)==120 && t.userPaused)
        // Drain the two renewals scheduled during the first 120 seconds.
        for _ in 0..<200 where t.tunnel!.renewals<2 {try await Task.sleep(for:.milliseconds(5))}
        // Paused standby keeps renewing the route and ends only after 30 minutes.
        t.tunnel!.renewals=0;t.renewedAt=120
        var expiredAt:Double?
        for second in stride(from:120.0,through:2000.0,by:1) {
            t.now=second
            if t.forgotten() {expiredAt=second-120;break}
        }
        precondition(expiredAt==QuietLimit.pausedSeconds)
        for _ in 0..<200 where t.tunnel!.renewals<30 {try await Task.sleep(for:.milliseconds(5))}
        precondition(t.tunnel!.renewals==30 && t.controls.renewals>=30)
        t.tunnel!.renewals=0
        precondition(t.quiet(from:0,to:10_800){t.session?.busyAt=($0/100).rounded(.down)*100}==nil && !t.userPaused)
        // One renewal a minute for three hours.
        for _ in 0..<200 where t.tunnel!.renewals<180 {try await Task.sleep(for:.milliseconds(5))}
        precondition(t.tunnel!.renewals==180)
        t.session?.busyAt=0
        precondition(t.quiet(from:20_000,to:20_400){t.ask=$0<20_080 ? 1:nil}==199 && t.userPaused)
        precondition(t.quiet(from:20_000,to:20_400){t.voice.talking=$0<20_080}==199 && t.userPaused)
        t.level=0.6
        precondition(t.quiet(from:20_000,to:20_400)==130 && t.userPaused)
        print("Passed the two-minute auto-pause and 30-minute standby limit")
        print("Passed 12s of failed lookups with input live, two channel resets, driver replacement, view invalidation, silent recovery, app switches and a fold")
    }
}
