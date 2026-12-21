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
        precondition(recovery.step(at:3,lastValid:0) == .reopenContext && recovery.paused)
        precondition(recovery.step(at:4,lastValid:0) == .poll && recovery.paused)
        precondition(recovery.step(at:5,lastValid:0) == .reopenContext)
        precondition(recovery.step(at:10,lastValid:0) == .replaceDriver)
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
        precondition(test.events==5 && test.taps==2)
        let driver=test.driver!
        precondition(driver.reads==0)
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
        let prior=driver.reads
        try await send([command("home",["type":"computer.press","key":"home"])],["succeeded"])
        precondition(driver.reads==prior+1)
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
    var reads=0,attempts=0,result=Outcome.sent
    func issue(_ c:Gesture,app:String?,expected:Int32,before:Double)async->Outcome {
        precondition(expected==42);attempts+=1;return result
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
    var lastFrameAt=20.0,lastContext=0.0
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
    var now=10.0,origin=0.0,lastInput=0.0,fenceAt=0.0,sentAt=0.0
    var perform:((Gesture)async throws->Bool)?
    var onError:((String?)->Void)?
    var onAnswer:((String)->Void)?
    var rejected=0,taps=0,events=0,switches=0,latencies=[Int]()
    func check(_ id:UUID)throws {precondition(id==ticket)}
    func ready(_ id:UUID)->Bool {id==ticket && !ended}
    func adopt(_ front:FlightScene,since start:Double,force:Bool=false){
        if force {revision+=1;scene.update(revision,after:start);fence()}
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
