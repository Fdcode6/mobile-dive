import Foundation

/// Only the foreground PID crosses the native session boundary.
struct FlightScene:Decodable, Sendable {
    let ok:Bool
    var pid:Int32?
    var reason:String?
    var valid:Bool {ok && (pid ?? 0)>0}
}

/// Wire format and device input capabilities. No content-based rules.
enum FlightPolicy {
    static func supports(_ input:Gesture)->Bool {
        guard input.valid else {return false}
        switch input {
        case .text(let text):return text.utf8.allSatisfy{ (32...126).contains($0) }
        case .paste, .copy:return true
        case .open(let name):return LaunchName.valid(name)
        case .openURL(let url):return Gesture.isValidLaunchURL(url)
        default:return true
        }
    }
}
