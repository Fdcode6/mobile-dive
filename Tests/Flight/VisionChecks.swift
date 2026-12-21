import Foundation
import CoreGraphics
import CoreText

@main struct VisionChecks {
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
        let mid=CGRect(x:0.38,y:0.45,width:0.24,height:0.04)
        let tap=Gesture.tap(0.50,0.47), elsewhere=Gesture.tap(0.50,0.30)
        var count=0
        func verify(_ condition:Bool,_ name:String) {
            count+=1
            if !condition {print("Visual guard regression: "+name);exit(1)}
        }
        for label in ["Enter Passcode", "Card Number","Verify using your one-time code","Face ID",
                      "Password","Confirm Purchase","Enter Your PIN","Double-click to Pay",
                      "Don’t Allow", "Allow Once","Trust This Computer?","Apple Account Verification Code"] {
            var p=VisualGuard.Policy()
            p.observe(label,in:mid)
            verify(!p.verdict.clear && !p.verdict.allows(tap),"protected prompt")
        }
        for label in ["Send","Allow","Authorize","Pay $71","Place Order","Buy Now","Delete All","Approve","Subscribe"] {
            var p=VisualGuard.Policy()
            p.observe(label,in:mid)
            let v=p.verdict
            verify(!v.allows(tap) && !v.allows(.enter) && v.allows(elsewhere),"button location")
            verify(!v.allows(.drag(0.50,0.30,0.50,0.47,0.3)) && !v.allows(.drag(0.50,0.47,0.50,0.30,0.3)),"gesture endpoints")
        }
        var search=VisualGuard.Policy()
        for title in ["News","Settings","Passwords","Wallet","Search","Send feedback","Checkout list","Passkeys"] {
            search.observe(title,in:mid)
        }
        verify(search.verdict.clear && search.verdict.allows(elsewhere) && !search.verdict.keyboard,"search results are not authentication")
        verify(search.verdict.allows(.open("Calculator")) && !search.verdict.allows(.open("Passwords")),"protected app name")
        var prompt=VisualGuard.Policy()
        prompt.observe("Test App would",in:mid);prompt.observe("like to send notifications",in:mid)
        verify(!prompt.verdict.clear,"split permission")
        var keys=VisualGuard.Policy()
        keys.observe("1 2 3",in:mid)
        verify(!keys.verdict.keyboard,"digits alone")
        keys.observe("q w e r t y u i o p",in:mid.offsetBy(dx:0,dy:0.3))
        keys.observe("123 Space Search",in:mid.offsetBy(dx:0,dy:0.4))
        verify(keys.verdict.keyboard && keys.verdict.allows(.text("Calculator")),"typing")
        let blank=sample([])
        verify(try await !VisualGuard.safeToShare(blank),"blank")
        let alarm=sample([("Enter Passcode",0.25)])
        verify(try await !VisualGuard.safeToShare(alarm),"code screen")
        let permission=sample([("Allow access to location?",0.37),("Don’t Allow",0.52),("Allow",0.60)],light:true)
        verify(try await !VisualGuard.inspect(permission,for:elsewhere),"real OCR permission")
        let payment=sample([("My basket",0.14),("Place Order",0.47),("Return to shop",0.66)])
        verify(try await !VisualGuard.inspect(payment,for:tap),"real OCR sensitive button")
        verify(try await VisualGuard.inspect(payment,for:elsewhere),"real OCR different point")
        let keyboard=sample([("Search",0.14),("Calculator",0.23),("Passwords",0.35),("Wallet",0.46),
            ("q w e r t y u i o p",0.73),("a s d f g h j k l",0.80),("z x c v b n m",0.87),("123    space    return",0.94)])
        verify(try await VisualGuard.hasVisibleKeyboard(keyboard),"real OCR keyboard")
        let nums:[(String,CGFloat)]=[("Calculator",0.14),("7     8     9      ×",0.55),("4     5     6     −",0.65),("1     2     3     +",0.75),("0       .         =",0.85)]
        let images=(0..<12).map { i in sample(nums+[(String(100+i),0.35)]) }
        let start=ProcessInfo.processInfo.systemUptime
        for image in images {
            verify(try await VisualGuard.inspect(image,for:.tap(0.50,0.55)),"ordinary keypad")
        }
        let ms=1000*(ProcessInfo.processInfo.systemUptime-start)/Double(images.count)
        print("Passed \(count) visual checks. Twelve synthetic portrait frames averaged \(Int(ms)) ms on this host.")
    }
}
