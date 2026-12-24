import Foundation
import CoreGraphics
import CoreText

@main @MainActor struct SessionChecks {
    static func sample(_ lines: [(String, CGFloat)], light: Bool = false) -> CGImage {
        let context = CGContext(data: nil, width: 704, height: 1536, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: light ? 0.98:0.04,alpha:1))
        context.fill(CGRect(x: 0,y: 0,width:704,height:1536))
        let attrs = [kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 34, nil),
                     kCTForegroundColorAttributeName: CGColor(gray:light ? 0.03:0.99,alpha:1)] as CFDictionary
        for (line, y) in lines {
            let text = CFAttributedStringCreate(nil,line as CFString,attrs)!
            let result = CTLineCreateWithAttributedString(text)
            context.textPosition = CGPoint(x:352 - CTLineGetTypographicBounds(result,nil,nil,nil)/2,y:1536*(1-y)-12)
            CTLineDraw(result,context)
        }
        return context.makeImage()!
    }
    static func main() async throws {
        var recovery=ControlRecovery()
        precondition(recovery.step(at:2,lastValid:0) == .poll && !recovery.paused)
        // A slow lookup alone never pauses input. Replacing the connection does.
        precondition(recovery.step(at:3,lastValid:0) == .reopenContext && !recovery.paused)
        precondition(recovery.step(at:4,lastValid:0) == .poll && !recovery.paused)
        precondition(recovery.step(at:5,lastValid:0) == .reopenContext && !recovery.paused)
        precondition(recovery.step(at:10,lastValid:0) == .replaceDriver && recovery.paused)
        recovery.restored()
        precondition(!recovery.paused && recovery.step(at:11,lastValid:10) == .poll)
        // Another app takes the microphone. Ask for it back, not too often,
        // and only give up after a while.
        var mic=MicWatch()
        precondition(mic.step(at:10,lastAudio:9.5) == .fine && mic.step(at:10.8,lastAudio:9.5) == .reclaim)
        precondition(mic.step(at:11.1,lastAudio:9.5) == .fine && mic.step(at:12.4,lastAudio:9.5) == .reclaim)
        precondition(mic.step(at:12.6,lastAudio:12.5) == .fine && mic.step(at:14,lastAudio:12.5) == .reclaim)
        precondition(mic.step(at:32,lastAudio:12.5) == .reclaim && mic.step(at:33,lastAudio:12.5) == .lost)
        let fixture = sample([("apple.com",0.08),("MacBook Pro",0.14),("Buy",0.18),
                              ("Learn more",0.38),("Search or enter website",0.86)],light:true)
        let test = TestSession()
        test.frame=fixture
        precondition(ScreenFrame.hasContrast(fixture))
        test.perform = { gesture in try await test.deliver(gesture,id:test.ticket) }
        test.onError = {_ in test.ended = true}
        func command(_ id:String, _ body:[String:Any])->[String:Any] {
            ["op":"ready","command_id":id,"command":body]
        }
        let click:[String:Any]=["type":"computer.click","x":360,"y":230]
        let enter:[String:Any]=["type":"computer.press","key":"enter"]
        func send(_ updates:[[String:Any]],_ expected:[String]) async throws {
            test.channel?.messages.removeAll()
            try await test.message(["type":"computer.commands","updates":updates])
            let got=await test.drained(expected.count)
            precondition(got==expected && !test.ended,"\(got)")
        }
        test.present()
        try await send([
            command("address",["type":"computer.click","x":360,"y":1100]),
            command("url",["type":"computer.text","text":"apple.com"]),
            command("go",enter),
            command("scroll",["type":"computer.scroll","dy":-120])
        ],Array(repeating:"succeeded",count:4))
        test.present()
        try await send([
            command("product",click)
        ],["succeeded"])
        precondition(test.events==5 && test.taps==2 && test.settled==1 && test.confirmed==4)
        let driver=test.driver!
        precondition(driver.reads==0)
        // Typing waits for a field tapped a moment ago to take focus.
        precondition(driver.times[1]-driver.times[0]>=0.19 && driver.times[2]-driver.times[1]<0.1)
        // Scrolls may follow each other. A tap chosen before them may not.
        let scroll:[String:Any]=["type":"computer.scroll","dy":-8]
        test.present()
        try await send([command("down1",scroll),command("down2",scroll),command("stale",click)],["succeeded","succeeded","failed"])
        precondition(test.counters["fail-click-moved"]==1 && test.events==7)
        test.present()
        driver.attempts=5;test.events=5
        for (n,mode) in [TestDriver.Outcome.changed,.uncertain].enumerated() {
            driver.result=mode
            try await send([command("fail\(n)",click),command("dependent\(n)",enter)],["failed","failed"])
            test.present()
            driver.result = .sent
            try await send([command("fail\(n)",click),command("new\(n)",click)],["failed","succeeded"])
        }
        precondition(test.events==7 && driver.attempts==9)
        try await test.message(["type":"computer.safety.started"])
        try await send([command("during",click)],["failed"])
        try await test.message(["type":"computer.safety.finished","outcome":"blocked"])
        test.present()
        try await send([command("confirm",["type":"computer.confirm"]),command("after-confirm",click)],["failed","failed"])
        test.present()
        try await send([command("after",click)],["succeeded"])
        test.frame=sample([])
        try await send([command("blank",click)],["failed"])
        test.frame=fixture
        test.present()
        try await send([command("retry",click)],["succeeded"])
        precondition(test.events==9 && driver.attempts==11)
        try await send([command("toolbar",["type":"computer.click","x":360,"y":1240]),command("siteMenu",["type":"computer.click","x":676,"y":71])],["succeeded","succeeded"])
        precondition(test.events==11)
        try await send([command("outside",["type":"computer.click","x":721,"y":120])],["failed"])
        precondition(test.counters["fail-click-bounds"]==1 && test.counters["blocked"]==1)
        precondition(test.counters["fail-click-delivery"]==3 && test.counters["fail-click-checking"]==1)
        test.present()
        // A switch needs no lookup and starts a new view at its first frame.
        let home:[String:Any]=["type":"computer.press","key":"home"]
        let old=test.revision
        try await send([command("home",home),command("early",click)],["succeeded","failed"])
        precondition(driver.reads==0 && test.revision==old+1 && test.arriving>test.now && test.sentAt==0)
        test.pump()
        try await send([command("landed",click)],["succeeded"])
        // Home on the Home Screen changes nothing. The still frame is the view.
        test.lastFrameAt=test.now
        test.present()
        let began=test.now
        try await send([command("again",home)],["succeeded"])
        precondition((0.4..<1).contains(test.now-began) && !test.scene.shown)
        test.pump()
        precondition(test.scene.shown)
        try await send([command("same",click)],["succeeded"])
        // The monitor sees an app open after the model already has its frame.
        let seen=test.now
        test.sent=[(seen-0.5,seen-0.45),(seen-0.2,seen-0.15)]
        test.sentAt=seen-0.15
        test.revision+=1
        test.changeView(test.revision,after:seen-0.3)
        precondition(test.scene.visibleSince==seen-0.15 && test.sentAt==seen-0.15 && test.fenceAt<=seen)
        try await send([command("open",click)],["succeeded"])
        // Without one, nothing is allowed until the next frame.
        test.revision+=1
        test.changeView(test.revision,after:test.now)
        try await send([command("blind",click)],["failed"])
        var still=FreshView()
        still.still(now:1)
        precondition(!still.shown)
        still.update(1,after:5)
        still.presented(1,captured:4,now:6)
        precondition(!still.shown)
        still.still(now:7)
        precondition(still.shown && still.admits(7.1) && !still.admits(6.9))
        try await errors()
        try await questions(fixture)
        try await longRun(fixture)
        try await test.message(["type":"session.closed"])
        precondition(test.ended && test.fault==nil)
        print("Apple product fixture, taps, Return, swipe, failed actions, stale batch, deduplication, refusal, confirmation, follow-up and close passed")
    }
}

extension SessionChecks {
    static let click:[String:Any]=["type":"computer.click","x":360,"y":230]
    static func ready(_ ids:[String])->[String:Any] {
        ["type":"computer.commands","updates":ids.map{["op":"ready","command_id":$0,"command":click] as [String:Any]}]
    }
    static func failure(_ body:()async throws->Void)async->FlightFault? {
        do {try await body();return nil} catch {return error as? FlightFault}
    }
    static func errors() async throws {
        func said(_ code:String,_ text:String="")->[String:Any] {["type":"error","error":["code":code,"message":text]]}
        // Before Skydive opens the session an error means it was refused.
        let refused=TestSession()
        var fault=await failure{try await refused.message(said("invalid_session","Unsupported field in session.computer."))}
        precondition(fault?.code==75 && fault?.trace=="invalid_session setup")
        // A declined call names the account, the limit or the app.
        let forbidden=Data(#"{"error":{"message":"Forbidden","type":"invalid_request_error","code":"forbidden"}}"#.utf8)
        precondition(FlightFault.declined(403,forbidden).code==76 && FlightFault.declined(403,forbidden).trace=="HTTP 403 forbidden access")
        precondition(FlightFault.declined(429,Data()).trace=="HTTP 429 unnamed usage" && FlightFault.declined(400,Data()).trace=="HTTP 400 unnamed setup")
        precondition(FlightFault.declined(503,Data("busy".utf8)).code==73)
        // An app too busy to answer holds up taps, but never the way out of it.
        let busy=TestSession()
        busy.frame=sample([("apple.com",0.08)],light:true)
        busy.present();busy.repairing=true
        let held=try await busy.deliver(.tap(0.5,0.5),id:busy.ticket), left=try await busy.deliver(.home,id:busy.ticket)
        precondition(!held && left)
        // After that it turns down one message. The call goes on.
        let test=TestSession()
        test.frame=sample([("apple.com",0.08)],light:true)
        test.perform={try await test.deliver($0,id:test.ticket)}
        test.onError={test.ended=true;test.fault=$0}
        test.onTrouble={test.notes.append($0)}
        try await test.message(["type":"session.created","session":["id":"x"]])
        for (n,text) in ["Too many desktop commands are awaiting results","Wait for outstanding input acknowledgments",
                         "Expected a valid computer-profile event","private words"].enumerated() {
            try await test.message(said("limit_exceeded",text))
            precondition(!test.ended && test.sentAt==0)
            test.present()
            test.channel?.messages.removeAll()
            try await test.message(ready(["after\(n)"]))
            let got=await test.drained(1)
            precondition(got==["succeeded"])
        }
        precondition(test.notes==["limit_exceeded backlog","limit_exceeded unacknowledged","limit_exceeded rejected","limit_exceeded other"])
        precondition(test.errors==4 && test.strikes==0 && test.counters["error-backlog"]==1)
        // Text and odd codes never reach the report.
        precondition(ServiceTrouble(said("My Secret","typed words")).note=="unnamed other")
        precondition(ServiceTrouble(["type":"error","code":"server_error"]).note=="server_error other")
        precondition(ServiceTrouble(["type":"error","error":"awaiting results"]).note=="unnamed backlog")
        // A close right after an error gives it as the reason.
        try await test.message(said("server_error"))
        try await test.message(["type":"closed","reason":"server_closed"])
        precondition(test.ended && test.fault?.trace=="server_error other" && test.notes.last=="closed server_closed")
        // So does a channel that closes while results are still leaving.
        let cut=TestSession();cut.accepted=true
        try await cut.message(said("server_error"))
        cut.channel=nil
        fault=await failure{try await cut.message(ready(["cut"]))}
        precondition(fault?.code==75)
        let dropped=TestSession()
        dropped.channel=nil
        fault=await failure{try await dropped.message(ready(["cut"]))}
        precondition(fault?.code==73)
        // Errors that can't get better end the call, and so does a dozen in a row.
        for code in ["usage_limit_reached","session_expired"] {
            let over=TestSession();over.accepted=true
            fault=await failure{try await over.message(said(code))}
            precondition(fault?.code==75)
        }
        let stuck=TestSession();stuck.accepted=true
        for _ in 0..<11 {try await stuck.message(said("server_error"))}
        fault=await failure{try await stuck.message(said("server_error"))}
        precondition(fault?.trace=="server_error other")
    }
    /// Only the owner says yes, and a question never ends the call.
    static func questions(_ frame:CGImage) async throws {
        let test=TestSession()
        test.frame=frame
        test.perform={try await test.deliver($0,id:test.ticket)}
        test.onHangup={test.hungUp+=1}
        test.onStep={if $0 == .review {test.reviews+=1}}
        func run(_ id:String,_ body:[String:Any],_ more:[[String:Any]]=[]) async throws->[String] {
            test.present()
            test.channel?.messages.removeAll()
            try await test.message(["type":"computer.commands","updates":[["op":"ready","command_id":id,"command":body] as [String:Any]]+more])
            return await test.drained(1+more.count)
        }
        func after(_ seconds:Double,_ act:@escaping ()->Void) {
            Task {try? await Task.sleep(for:.seconds(seconds));act()}
        }
        let pay:[String:Any]=["type":"computer.confirm","title":"Pay 12.40 at Corner Cafe","description":"With the saved card"]
        // Nowhere to ask means no.
        var got=try await run("nobody",pay)
        precondition(got==["failed"] && test.hungUp==0)
        var shown=[OwnerAsk](),closed=0
        test.onAsked={_ in closed+=1}
        test.onAsk={shown.append($0);let id=$0.id;after(0.15){test.answer(UUID(),true);test.answer(id,true);test.answer(id,false)};return true}
        let driver=test.driver!
        let before=driver.attempts
        got=try await run("yes",pay)
        precondition(got==["succeeded"] && shown.last?.text=="Pay 12.40 at Corner Cafe. With the saved card" && closed==1)
        precondition(driver.attempts==before && test.asked==nil,"nothing runs while a question waits")
        test.onAsk={let id=$0.id;after(0.1){test.answer(id,false)};return true}
        got=try await run("no",pay)
        precondition(got==["failed"])
        // Skydive takes the question back, or nobody answers. Neither is a yes.
        test.onAsk={_ in after(0.1){test.withdrawn=true};return true}
        got=try await run("back",pay)
        precondition(got==["failed"])
        test.withdrawn=false
        test.onAsk={_ in after(0.1){test.now+=91};return true}
        got=try await run("silence",pay)
        precondition(got==["failed"] && test.hungUp==0 && test.reviews==0)
        // Hanging up right after a question would cut the owner off.
        let ink:[String:Any]=["type":"computer.ink","tool":"text1","text":"Which table should I book?"]
        got=try await run("question",ink)
        precondition(got==["succeeded"] && test.line.waiting)
        got=try await run("bye1",["type":"computer.hangup"])
        precondition(got==["failed"] && test.hungUp==0)
        // A written answer goes out as the owner's words.
        precondition(!test.say("  \n") && test.say(" The 8:15 one ") && !test.line.waiting)
        precondition(test.channel?.texts==["The 8:15 one"])
        test.present()
        try await test.message(["type":"computer.commands","updates":[["op":"ready","command_id":"bye2","command":["type":"computer.hangup"]] as [String:Any]]])
        precondition(test.hungUp==1)
        // It can still leave when it insists.
        _=try await run("question2",ink)
        for n in 0..<3 {
            test.present()
            try await test.message(["type":"computer.commands","updates":[["op":"ready","command_id":"insist\(n)","command":["type":"computer.hangup"]] as [String:Any]]])
        }
        precondition(test.hungUp==2)
        try await test.message(["type":"session.closed","reason":"hangup"])
        precondition(test.hungUp==3)
        got=try await run("turn",["type":"computer.stop"])
        precondition(got==["succeeded"])
        // What is shown is one clean, short line.
        precondition(OwnerAsk([:]).text=="Take the next step on this screen.")
        precondition(OwnerAsk(["title":"Send\u{7}\n it","message":"SEND it"]).text=="Send it")
        precondition(OwnerAsk(["text":String(repeating:"a",count:900)]).text.count==240)
        func data(_ body:[String:Any])->Data {try! JSONSerialization.data(withJSONObject:body)}
        precondition(CallLine.takesBack(data(["type":"session.closed"])) && CallLine.takesBack(data(["type":"computer.confirm.cancel"])))
        precondition(CallLine.takesBack(data(["type":"computer.commands","updates":[["op":"ready","command":["type":"computer.confirm.cancel"]]]])))
        precondition(!CallLine.takesBack(data(["type":"computer.commands","updates":[["op":"ready","command":["type":"computer.ink","text":"closed"]]]])))
    }
    /// A game can ask for hundreds of taps. Skydive hears about them as they
    /// happen, in messages it accepts.
    static func longRun(_ frame:CGImage) async throws {
        let test=TestSession()
        test.frame=frame
        test.perform={gesture in
            try await Task.sleep(for:.milliseconds(10))
            // The frame sender runs beside the taps, so the view stays current.
            test.pump()
            return try await test.deliver(gesture,id:test.ticket)
        }
        test.present()
        test.channel?.messages.removeAll()
        try await test.message(ready((0..<40).map{"tap\($0)"}))
        var got=await test.drained(40)
        precondition(got==Array(repeating:"succeeded",count:40),"\(test.counters)")
        // Steps keep a quiet call open. Tidying up its drawings doesn't.
        let worked=test.busyAt
        precondition(test.now-worked<1)
        try await test.message(["type":"computer.commands","updates":[["op":"ready","command_id":"clear","command":["type":"computer.annotations.clear"]]]])
        precondition(test.busyAt==worked)
        // A long call forgets old results, never the newest.
        for n in 0..<4100 {test.receipts["old\(n)"]=[:];test.filed.append("old\(n)")}
        try await test.message(ready(["next"]))
        precondition(test.receipts.count==test.filed.count && test.filed.count<4000 && test.receipts["next"] != nil && test.receipts["tap0"]==nil)
        _=await test.drained(42)
        let sizes=test.channel!.messages
        precondition(sizes.map(\.count).max()!<=16 && sizes.count>=5,"\(sizes.map(\.count))")
        // Many short batches that finish at once share messages, a little apart.
        test.sentAt=0
        test.channel?.messages.removeAll()
        for n in 0..<50 {try await test.message(ready(["late\(n)"]),step:0)}
        got=await test.drained(50)
        precondition(got==Array(repeating:"failed",count:50))
        let gaps=zip(test.channel!.times.dropFirst(),test.channel!.times).map{$0-$1}
        precondition(gaps.allSatisfy{$0>=0.024} && test.channel!.messages.allSatisfy{$0.count<=16})
    }
}

struct GlideError:Error { init(_ message:String) {} }
struct Incoming {let bytes:Data;let arrival:Double}
struct RTCDataBuffer {
    let data:Data
    init(data:Data,isBinary:Bool){ self.data=data }
}
final class Sink {
    var messages=[[String]]() {didSet {if messages.isEmpty {times=[]}}}
    var times=[Double](),texts=[String]()
    enum State {case open,closed}
    let readyState=State.open
    func sendData(_ buffer:RTCDataBuffer)->Bool {
        let obj=try! JSONSerialization.jsonObject(with:buffer.data) as! [String:Any]
        if obj["type"] as? String=="input.text.append" {texts.append(obj["text"] as! String);return true}
        times.append(ProcessInfo.processInfo.systemUptime)
        messages.append((obj["results"] as! [[String:Any]]).map{$0["status"] as! String})
        return true
    }
}
final class TestDriver {
    enum Outcome {case changed,uncertain,sent}
    var reads=0,attempts=0,result=Outcome.sent,times=[Double]()
    func issue(_ c:Gesture,app:String?,before:Double)async->Outcome {
        attempts+=1;times.append(ProcessInfo.processInfo.systemUptime);return result
    }
    func resolve(_ name:String)async->String?{nil}
    func current()async->FlightScene?{ reads+=1;return FlightScene(ok:true,pid:42) }
}
@MainActor final class TestSession {
    var counters=[String:Int]()
    var onStep:((SessionStep)->Void)?
    var scrolling=false
    var ended=false,active=true,alive=true,checking=false,pending=false,userPaused=false
    var frame:CGImage?
    var lastFrameAt=1e9,lastContext=0.0,arriving=0.0,tapped=0.0,changed=0.0
    var movedAt=0.0,switchedAt=0.0,sent=[(captured:Double,at:Double)](),settled=0,confirmed=0
    let beat:AsyncStream<Void>.Continuation?=nil
    func settle()async throws {settled+=1}
    func confirm(){confirmed+=1}
    var latestFrame:CGImage? {frame}
    var service:TestSession? {self}
    var session:TestSession? {self}
    var capture:TestSession? {self}
    var driver:TestDriver?=TestDriver()
    var channel:Sink?=Sink()
    let ticket=UUID()
    var pid:Int32=42, revision:UInt64=1
    var scene=FreshView(),cursor=PilotCursor(width:720,height:1280)
    var receipts=[String:[String:Any]](),filed=[String](),busyAt=0.0
    var origin=0.0,fenceAt=0.0,sentAt=0.0
    private var skew = -ProcessInfo.processInfo.systemUptime
    var now:Double {
        get {10+skew+ProcessInfo.processInfo.systemUptime}
        set {skew+=newValue-now}
    }
    var perform:((Gesture)async throws->Bool)?
    var onError:((FlightFault?)->Void)?
    var onTrouble:((String)->Void)?
    var onHangup:(()->Void)?,onAsk:((OwnerAsk) async->Bool)?,onAsked:((OwnerAsk)->Void)?
    var lastApp:String?
    var line=CallLine(),asked:(id:UUID,yes:Bool?)?,withdrawn=false,hungUp=0,reviews=0
    struct Peek {func asking(){}}
    let peek=Peek()
    var accepted=false,strikes=0,errors=0,trouble:(what:ServiceTrouble,at:Double)?
    var outbox=[[String:Any]](),heldSince=0.0,postedAt=0.0,later:Task<Void,Never>?
    var fault:FlightFault?,notes=[String]()
    /// Results leave a moment apart, so wait for the ones this step expects.
    func drained(_ count:Int)async->[String] {
        let end=ProcessInfo.processInfo.systemUptime+3
        while channel!.messages.joined().count<count,ProcessInfo.processInfo.systemUptime<end {
            try? await Task.sleep(for:.milliseconds(2))
        }
        return Array(channel!.messages.joined())
    }
    var onAnswer:((String)->Void)?
    var rejected=0,taps=0,events=0,switches=0,latencies=[Int]()
    func check(_ id:UUID)throws {precondition(id==ticket)}
    /// The controls are being repaired. The screen still arrives.
    var repairing=false
    func mediaReady(_ id:UUID)->Bool {id==ticket && !ended}
    func ready(_ id:UUID)->Bool {mediaReady(id) && !repairing}
    /// What the frame sender does with the latest capture.
    func pump(){
        scene.presented(revision,captured:min(lastFrameAt,now),now:now)
        sentAt=now
    }
    func present(){
        now+=0.1
        scene.update(revision,after:now-0.01)
        scene.presented(revision,captured:now,now:now)
        sentAt=now
    }
    func message(_ obj:[String:Any],step:Double=0.01)async throws {
        now+=step
        try await handle(Incoming(bytes:JSONSerialization.data(withJSONObject:obj),arrival:now))
    }
    // The test script inserts the production functions here.
}
