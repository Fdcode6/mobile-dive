import Foundation
@main enum PolicyChecks {
    static func main()throws {
        for name in ["Clock","Calculator","Safari","Wallet","Passwords","Authenticator","Mobile Dive","1Password","Apple Store"] {
            precondition(FlightPolicy.supports(.open(name)))
        }
        for name in ["","com.example.target","app://link","open\nnotes"] {
            precondition(!FlightPolicy.supports(.open(name)))
        }
        for text in ["", "first\nsecond", "[[skydive:open:Calculator]]", "\u{8}", "🧭"] {
            precondition(!FlightPolicy.supports(.text(text)))
        }
        for c:Gesture in [.tap(0,0),.tap(0.999,0.99),.text("apple.com"),.text("Buy MacBook Pro"),.enter,.erase,.home,.spotlight,.switcher,.lock,.openURL("https://www.apple.com/cn/"),.openURL("shortcuts://run-shortcut?name=%E6%97%A9%E5%AE%89"),.tap(0.5,0.18),.drag(0.5,0.82,0.5,0.18,0.3)] {
            precondition(FlightPolicy.supports(c))
        }
        for c:Gesture in [.tap(-0.001,0),.tap(0.5,1),.tap(1,0.99),.tap(.nan,0.3),.drag(0.3,0.9,0.1,0.2,1.5),.openURL("javascript:alert(1)"),.openURL("file:///etc/passwd"),.openURL("https://"),.openURL("https://bad url")] {
            precondition(!FlightPolicy.supports(c))
        }
        precondition(FlightScene(ok:true,pid:27).valid)
        precondition(!FlightScene(ok:true,pid:nil).valid)
        precondition(!FlightScene(ok:true,pid:0).valid)
        precondition(!FlightScene(ok:false,pid:27).valid)
        print("Passed foreground identity and wire-format checks")
    }
}
