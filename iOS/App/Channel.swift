import Foundation
import Security

// The test runner's default Keychain access group is the only shared space.
// The app's credentials are in its own, separate default group. Nothing
// listens on a TCP port for input. Each side owns its own status slot.
enum LinkBox {
    enum Slot: String { case control, request, state, answer, wake }
    enum Problem: Error { case unavailable(OSStatus), oversized, invalid }
    static var clock: Double { ProcessInfo.processInfo.systemUptime }
    #if DIVE_ONE
    // No interprocess channel in the one-app development build. A control
    // request, nonce or reply cannot survive process termination.
    @MainActor private static var entries:[Slot:Data]=[:]
    @MainActor static func load<T:Decodable>(_ slot:Slot,_ type:T.Type)->T? {
        guard let data=entries[slot] else {return nil}
        return try? JSONDecoder().decode(type,from:data)
    }
    @MainActor static func put<T:Encodable>(_ slot:Slot,_ value:T)throws {
        let data=try JSONEncoder().encode(value)
        guard data.count<=3072 else {throw Problem.oversized}
        entries[slot]=data
    }
    @MainActor static func clear(_ slot:Slot){entries[slot]=nil}
    #else
    static func identity(_ slot: Slot) -> [String:Any] {
        var query: [String:Any] = [kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:"local.divelab.solo.control.v2",
            kSecAttrAccount as String:slot.rawValue,
            kSecAttrSynchronizable as String:false]
        if let group = Bundle.main.infoDictionary?["StartLinkGroup"] as? String {
            query[kSecAttrAccessGroup as String] = group
        }
        return query
    }
    static func load<T:Decodable>(_ slot:Slot, _ type:T.Type) -> T? {
        var q=identity(slot)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result)==errSecSuccess,
              let d=result as? Data, d.count<=3072 else {return nil}
        return try? JSONDecoder().decode(type, from:d)
    }
    static func put<T:Encodable>(_ slot:Slot,_ value:T) throws {
        let data=try JSONEncoder().encode(value)
        guard data.count<=3072 else {throw Problem.oversized}
        let q=identity(slot)
        let fields:[String:Any]=[kSecValueData as String:data,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var result=SecItemUpdate(q as CFDictionary,fields as CFDictionary)
        if result==errSecItemNotFound {
            result=SecItemAdd(q.merging(fields){_,v in v} as CFDictionary,nil)
        }
        guard result==errSecSuccess else {throw Problem.unavailable(result)}
    }
    static func clear(_ slot:Slot) {SecItemDelete(identity(slot) as CFDictionary)}
    #endif
}

struct Connection: Codable {
    enum Mode:String,Codable {case local, live}
    let runner:UUID
    let id:UUID
    let mode:Mode
    var tick:Double
    func fresh(_ now:Double) -> Bool { now >= tick && now - tick < 2.5 }
    func same(as other:Connection) -> Bool {
        runner==other.runner && id==other.id && mode==other.mode
    }
}
enum Gesture:Codable, Equatable {
    case tap(Double,Double), drag(Double,Double,Double,Double,Double), longPress(Double,Double,Double), pinch(Double,Double,Double,Double,Double)
    case text(String), paste(String), copy(String), enter, erase
    case home, spotlight, switcher, volumeUp, volumeDown, lock, open(String), openURL(String)
    var navigation:Bool {
        switch self {case .home,.spotlight,.switcher,.lock,.open,.openURL:return true;default:return false}
    }
    static func isValidLaunchURL(_ raw: String) -> Bool {
        guard !LaunchName.reserved(raw), (1...2048).contains(raw.utf8.count),
              !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) || $0.value >= 0x80 }),
              let parsed = URL(string: raw),
              let scheme = parsed.scheme?.lowercased(),
              ["https", "http", "shortcuts", "maps", "mailto"].contains(scheme) else {
            return false
        }
        switch scheme {
        case "https", "http":
            guard let host = parsed.host, !host.isEmpty else { return false }
            return true
        case "shortcuts", "maps":
            let hasHost = !(parsed.host ?? "").isEmpty
            let hasPath = !parsed.path.isEmpty
            return hasHost || hasPath
        case "mailto":
            let rest = String(raw.dropFirst("mailto:".count))
            return !rest.isEmpty
        default:
            return false
        }
    }
    var types:Bool {
        switch self {case .text,.paste,.enter,.erase:return true;default:return false}
    }
    var usesPasteboard:Bool {
        switch self {case .paste,.copy:return true;default:return false}
    }
    /// 生成围绕目标区域 `place` 的安全滚动轨迹：仅当明确传入顶部区域（`y <= 0.34`，如下半屏被软键盘遮挡时传 `y=300`）才将起手点收拢在遮挡物上方，
    /// 避免常规列表传入中上部坐标（如 `y=380~420`）时误缩水滑动行程；侧轴钳制在 `[0.15, 0.85]` 安全腹地防擦边。
    static func stroke(_ far:Double,ahead:Bool,sideways:Bool,at place:CGPoint?,safeLane:ClosedRange<Double> = 0.1...0.9)->(CGPoint,CGPoint) {
        let middle=(sideways ? place?.x:place?.y).map { Double($0) } ?? 0.5
        let lane=min(max((sideways ? place?.y:place?.x).map { Double($0) } ?? 0.5,safeLane.lowerBound),safeLane.upperBound)
        let covered = !sideways && middle<=0.34
        let cap = far > 0.70 ? 0.89 : 0.85
        let floor = far > 0.70 ? 0.11 : 0.12
        let minSpan = (ahead && covered) ? min(far, 0.3) : far
        let start=min(max((ahead ? middle:1-middle)+min(far/2,ahead && covered ? 0.13:(far > 0.70 ? 0.39:0.35)),floor+minSpan),cap)
        let end=max(start-far,floor)
        func point(_ v:Double)->CGPoint {
            let v=ahead ? v:1-v
            return sideways ? CGPoint(x:v,y:lane):CGPoint(x:lane,y:v)
        }
        return (point(start),point(end))
    }
    /// 普通拖拽若从屏幕最底边（`y > 0.955`）起手，会被 iOS 识别为底部 Home 横条手势而离开当前应用；自动抬至安全边界内。
    var staying:Gesture {
        let edge=0.955
        guard case let .drag(x,y,u,v,d)=self,y>edge,x != u || v<edge else {return self}
        return .drag(x,edge,u,min(v,edge),d)
    }
    var valid:Bool {
        func good(_ x:Double,_ y:Double)->Bool {x.isFinite && y.isFinite && x>=0 && x<1 && y>=0 && y<1}
        switch self {
        case let .tap(x,y):return good(x,y)
        case let .drag(x,y,u,v,d):return good(x,y) && good(u,v) && (0.15...0.65).contains(d) && (x != u || y != v)
        case let .longPress(x,y,d):return good(x,y) && d.isFinite && (0.4...3.0).contains(d)
        case let .pinch(x,y,scale,degrees,d):
            return good(x,y) && scale.isFinite && degrees.isFinite && d.isFinite
                && (0.25...4.0).contains(scale) && (-180...180).contains(degrees) && (0.15...2.0).contains(d)
        case .text(let s):return !LaunchName.reserved(s) && (1...128).contains(s.utf8.count) && !s.unicodeScalars.contains{CharacterSet.controlCharacters.contains($0)}
        case .paste(let s):return !LaunchName.reserved(s) && (1...4000).contains(s.utf8.count) && !s.unicodeScalars.contains{CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\r" && $0 != "\t"}
        case .copy(let s):return !LaunchName.reserved(s) && (1...16000).contains(s.utf8.count) && !s.unicodeScalars.contains{CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\r" && $0 != "\t"}
        case .open(let name):return LaunchName.valid(name)
        case .openURL(let url):return Self.isValidLaunchURL(url)
        case .home,.spotlight,.switcher,.volumeUp,.volumeDown,.lock,.enter,.erase:return true
        }
    }
}
struct Input: Codable {
    let id:UUID
    let runner:UUID
    let call:UUID
    let tick:Double
    let gesture:Gesture
    var view:UInt64=0
    func accepts(_ link:Connection, now:Double) -> Bool {
        link.fresh(now) && link.mode == .live && runner==link.runner && call==link.id && now>=tick && now-tick<1.25 && gesture.valid
    }
}
struct Reply:Codable {
    let id:UUID
    let call:UUID
    let ok:Bool
    var view:UInt64=0
    var changedAt:Double=0
    var dispatchMS:Int=0
    var costMS:Int=0
    var changed:Bool=false
    var usedDirect:Bool=false
}
struct Beacon:Codable {
    enum Status:String,Codable {
        case ready, opening, controlling, tested, failed, homeUnavailable, uncertain, left, expired, protected, stopped
    }
    let runner:UUID
    let call:UUID?
    let state:Status
    let tick:Double
    var view:UInt64=0
    var changedAt:Double=0
    var echo:UUID?=nil
    func alive(_ now:Double) -> Bool {state != .stopped && now>=tick && now-tick<4.5}
}

/// Owned by one runner for its entire lifetime. Claim before delivery, including
/// actions whose outcome later becomes uncertain, so A → B → A cannot repeat A.
struct ReplayGuard {
    private var used = Set<UUID>()

    mutating func claim(_ input: Input, on link: Connection, now: Double) -> Bool {
        input.accepts(link, now: now) && used.insert(input.id).inserted
    }
}
