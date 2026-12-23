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

/// Reject missing, stale host and changing foreground results. A single
/// successful lookup after a gap never counts as a stable screen.
struct ControlFrontGate {
    private var last:Int32?
    private var gate=StartGate()
    private var sampledAt:Double?
    mutating func sample(_ pid:Int32?,at time:Double)->Int32? {
        let valid=pid.flatMap { $0>0 && $0 != ProcessInfo.processInfo.processIdentifier ? $0:nil }
        // Samples collected during signaling count only when continuous.
        // A suspended task must establish a fresh interval before arming.
        if valid != last || sampledAt.map({time < $0 || time-$0 > 0.25}) == true {
            gate=StartGate();last=valid
        }
        sampledAt=time
        return gate.sample(active:valid != nil,at:time) ? valid:nil
    }
}
