import Foundation

/// rr_device_tap returns allocated JSON for *both* success and failure.
/// No raw library messages are persisted or shown to the user.
enum TapReceipt:Equatable,Sendable {
    case accepted,failed,unreadable

    private struct Reply:Decodable {
        let ok:Bool
        let invalid:Bool?
        let error:String?
    }
    static func consume(_ message:UnsafeMutablePointer<CChar>?,
                        free:(UnsafeMutablePointer<CChar>)->Void)->Self {
        guard let message else {return .unreadable}
        defer {free(message)}
        let size=strnlen(message,8193)
        guard size>0,size<=8192,
              let reply=try? JSONDecoder().decode(Reply.self,from:Data(bytes:message,count:size)) else {return .unreadable}
        guard reply.ok else {return .failed}
        guard reply.invalid != true,reply.error == nil else {return .unreadable}
        return .accepted
    }
    var event:String {
        switch self {
        case .accepted:return "transport-accepted"
        case .failed:return "transport-error"
        case .unreadable:return "transport-unconfirmed"
        }
    }
    func verified(touched:Bool,elapsed:TimeInterval)->Bool {
        self == .accepted && touched && elapsed>=0 && elapsed<6
    }
}
