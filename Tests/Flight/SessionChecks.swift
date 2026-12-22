import Foundation
import CoreGraphics
import CoreText

@main struct SessionChecks {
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
            try await test.message(["type":"computer.commands","updates":updates])
            precondition(test.channel?.results==expected && !test.ended)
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
        try await test.message(["type":"session.closed"])
        precondition(test.ended)
        print("Apple product fixture, taps, Return, swipe, failed actions, stale batch, deduplication, refusal, confirmation, follow-up and close passed")
    }
}

struct GlideError:Error { init(_ message:String) {} }
struct Incoming {let bytes:Data;let arrival:Double}
struct RTCDataBuffer {
    let data:Data
    init(data:Data,isBinary:Bool){ self.data=data }
}
final class Sink {
    var results=[String]()
    func sendData(_ buffer:RTCDataBuffer)->Bool {
        let obj=try! JSONSerialization.jsonObject(with:buffer.data) as! [String:Any]
        results=(obj["results"] as! [[String:Any]]).map{$0["status"] as! String}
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
final class TestSession {
    var counters=[String:Int]()
    var onStep:((SessionStep)->Void)?
    var scrolling=false
    var ended=false,active=true,alive=true,checking=false,pending=false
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
    var receipts=[String:[String:Any]]()
    var origin=0.0,fenceAt=0.0,sentAt=0.0
    private var skew = -ProcessInfo.processInfo.systemUptime
    var now:Double {
        get {10+skew+ProcessInfo.processInfo.systemUptime}
        set {skew+=newValue-now}
    }
    var perform:((Gesture)async throws->Bool)?
    var onError:((String?)->Void)?
    var onAnswer:((String)->Void)?
    var rejected=0,taps=0,events=0,switches=0,latencies=[Int]()
    func check(_ id:UUID)throws {precondition(id==ticket)}
    func ready(_ id:UUID)->Bool {id==ticket && !ended}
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
    func message(_ obj:[String:Any])async throws {
        now+=0.01
        try await handle(Incoming(bytes:JSONSerialization.data(withJSONObject:obj),arrival:now))
    }
    // The test script inserts the production functions here.
}
