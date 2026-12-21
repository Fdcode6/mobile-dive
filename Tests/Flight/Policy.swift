import Foundation
@main enum PolicyChecks {
    static func main()throws {
        let basic=FlightScene(ok:true,pid:27,bundle:"com.apple.calculator",inspected:true,alert:false,secure:false,keyboard:false,editable:false,protected:false)
        precondition(basic.allowsInput)
        for b in ["com.apple.Passbook","com.apple.coreauthui","com.apple.Passwords","io.github.pallavag.skydive.live","local.divelab.diveflight","com.example.authenticator","org.example.xctrunner",""] {
            precondition(!FlightPolicy.allowed(b))
        }
        for name in ["Clock","Maps","Calculator","App Store","Messages","Calendar","Mail","Safari"] {
            precondition(FlightPolicy.supports(.open(name)))
        }
        for name in ["","Wallet","1Password","Mobile Dive","Dive Flight","com.example.target","app://link","open\nnotes"] {
            precondition(!FlightPolicy.supports(.open(name)))
        }
        for text in ["", "first\nsecond", "[[skydive:open:Calculator]]", "\u{8}", "🧭"] {
            precondition(!FlightPolicy.supports(.text(text)))
        }
        for c:Gesture in [.text("hello world"),.enter,.erase] {
            precondition(FlightPolicy.supports(c) && FlightPolicy.needsKeyboard(c))
        }
        for c:Gesture in [.home,.spotlight,.switcher,.tap(0.5,0.5),.drag(0.5,0.6,0.5,0.4,0.3)] {
            precondition(FlightPolicy.supports(c) && !FlightPolicy.needsKeyboard(c))
        }
        for c:Gesture in [.tap(0,0),.tap(0.5,0.99),.tap(.nan,0.3),.drag(0.3,0.9,0.1,0.2,1.5)] {
            precondition(!FlightPolicy.supports(c))
        }
        for flag in [true,nil] as [Bool?] {
            var scene=basic;scene.alert=flag;precondition(!scene.allowsInput)
            scene=basic;scene.secure=flag;precondition(!scene.allowsInput)
            scene=basic;scene.protected=flag;precondition(!scene.allowsInput)
        }
        var denied=basic
        denied.inspected=false;precondition(!denied.allowsInput)
        denied=basic;denied.pid=nil;precondition(!denied.allowsInput)
        denied=basic;denied.bundle="com.apple.Passwords";precondition(!denied.allowsInput)
        precondition(!(try! JSONDecoder().decode(FlightScene.self,from:Data(#"{"ok":false,"reason":"walk"}"#.utf8))).allowsInput)
        print("Flight input policy checks passed")
    }
}
