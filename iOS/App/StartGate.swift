import Foundation
/// Apple's picker may still own focus after the first media callback. Require
/// a short continuous interval back in the host before starting a paid call.
struct StartGate {
    private var activeAt:Double?
    mutating func sample(active:Bool,at time:Double)->Bool {
        guard active else {activeAt=nil;return false}
        if activeAt==nil {activeAt=time}
        guard let activeAt else {return false}
        return time-activeAt >= 0.28
    }
}
