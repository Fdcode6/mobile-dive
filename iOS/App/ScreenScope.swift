import Foundation

/// A generation is local to the two development processes and reveals no
/// app identities to the transport. It advances even on A → B → A switches.
struct ScreenScope {
    private(set) var view:UInt64=0
    private(set) var changedAt:Double=0
    private(set) var process:Int32=0
    mutating func bind(_ pid:Int32, at time:Double, force:Bool=false) {
        if pid != process || force {
            process=pid;view &+= 1;changedAt=time
        }
    }
    func permits(_ command:Input, visiblePID:Int32) -> Bool {
        process>0 && process==visiblePID && view>0 && command.view==view && command.tick>=changedAt
    }
}

struct FreshView {
    private(set) var view:UInt64=0
    private(set) var visibleSince=Double.infinity
    private(set) var minCapture=0.0
    @discardableResult mutating func update(_ revision:UInt64,after minimum:Double) -> Bool {
        guard revision>view else {return false}
        view=revision;visibleSince = .infinity
        minCapture=minimum
        return true
    }
    mutating func presented(_ revision:UInt64,captured:Double,now:Double) {
        guard view != 0, revision==view, captured>minCapture, captured<=now else {return}
        if !visibleSince.isFinite {visibleSince=now}
    }
    func admits(_ arrival:Double) -> Bool {
        view>0 && arrival.isFinite && visibleSince.isFinite && arrival>=visibleSince
    }
}
