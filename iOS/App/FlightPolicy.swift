import Foundation

/// Only a small set of local safety flags leaves the paired input adapter.
/// The control service never receives the device's application inventory.
struct FlightScene:Decodable, Sendable {
    let ok:Bool
    var pid:Int32?
    var bundle:String?
    var inspected:Bool?
    var alert:Bool?
    var secure:Bool?
    var keyboard:Bool?
    var editable:Bool?
    var protected:Bool?
    var reason:String?
    var valid:Bool {ok && (pid ?? 0)>0}
    var allowsInput:Bool {
        valid && inspected == true && alert == false && secure == false && protected == false && !blocked
    }
    var blocked:Bool {
        if alert==true || secure==true || protected==true {return true}
        guard let bundle,!bundle.isEmpty else {return false}
        return !FlightPolicy.allowed(bundle)
    }
    var isHome:Bool {bundle?.lowercased()=="com.apple.springboard"}
}
enum FlightPolicy {
    private static let excluded:Set<String>=[
        "com.apple.passwords","com.apple.passbook","com.apple.wallet","com.apple.authkitui.authkituiservice",
        "com.apple.springboard.authui","com.apple.securityuiviewservice","com.apple.incallservice",
        "com.apple.coreauthui","com.apple.paymentservices","com.apple.passbookuiservice",
        "com.apple.mobilephone.incallservice","com.apple.authkitui","com.apple.appleaccount",
        "com.google.authenticator","com.microsoft.azureauthenticator","com.agilebits.onepassword-ios",
        "com.1password.1password","com.apple.mobileactivation","com.apple.mobiletimer.alarmkitextension"
    ]
    static func allowed(_ id:String)->Bool {
        let key=id.lowercased()
        return !key.isEmpty && !key.hasPrefix("io.github.pallavag.skydive.live") && !key.hasPrefix("local.divelab.") && !key.hasSuffix(".xctrunner") && !key.contains(".xctrunner.") && !excluded.contains(key) && !key.contains("authenticator")
    }
    static func permittedLabel(_ label:String)->Bool {
        LaunchName.valid(label) && !["wallet","passwords","1password","authenticator","mobile dive","dive flight","dive one","dive helper","dive solo"].contains(label.lowercased())
    }
    static func supports(_ input:Gesture)->Bool {
        guard input.valid else {return false}
        switch input {
        case .text(let text):return text.utf8.allSatisfy{ (32...126).contains($0) }
        case .open(let name):return permittedLabel(name)
        default:return true
        }
    }
    static func needsKeyboard(_ g:Gesture)->Bool {
        switch g { case .text,.erase,.enter:return true;default:return false }
    }
}
