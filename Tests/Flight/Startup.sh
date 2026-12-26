#!/bin/bash
set -euo pipefail
# Exercise the production startup logic up to the picker using only local doubles.
# This never presents system UI or accesses a network, phone, pairing or account.
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-start.XXXXXXXX")
trap 'rm -r "$work"' EXIT
swiftfile="$work/Start.swift"
cat >"$swiftfile" <<'SWIFT'
import Foundation
import CoreGraphics
enum Scenario:CaseIterable { case staleFront, signedOut, unpaired, micDenied, locked, routeFails, departed, refused, unknownContext, wrongApp, good, changing, stillBlocked, delayed, stale, rejectedPair, failureAfterVerify, goodCheck, routeLost, cancelBeforeRetry, lostAfterRestore, missing, staleImage, ambiguousImage, approved, preinstalled, unknownAfter, changedLater, ticketDenied, cancelledDownload, authMissing, installFailure, noSecondWrite, wrongAppAfter, wifiRequired, assetsFailed, cancelAfterTicket, otherInstall, inventoryFail, devOff, lostReply, refusedWrite, lateService, invisibleImage, developerOff, silentPort, movedPort, stalledOnce, cellularCheck, readerStalled }
@MainActor var scenario=Scenario.good
@MainActor var trace:[String]=[]
enum State { case active, inactive, foregroundActive, idle, waking, denied, ok }
struct GlideError:Error { var message:String;var account=false; init(_ s:String){message=s} }
struct UIWindowScene {var activationState:State = .foregroundActive; var screen=Screen()}
struct Screen {var bounds:CGRect = .zero}
@MainActor struct MockApp {
    var isIdleTimerDisabled=false
    var applicationState:State {scenario == .departed && trace.contains("open") ? .inactive : .active }
    var isProtectedDataAvailable:Bool {scenario != .locked}
    var connectedScenes:[Any]=[UIWindowScene()]
}
@MainActor struct AVAudioApplication {
    static let shared=AVAudioApplication()
    var recordPermission:State {scenario == .micDenied ? .denied : .ok}
}
@MainActor struct PairStore {
    static var present:Bool {scenario != .unpaired}
    static func read()throws->Data {trace.append("pairing");return Data()}
}
enum DeveloperMode {@MainActor static func enabled()->Bool? {scenario == .developerOff ? false : nil}}
enum FlightPort {
    struct Advert {let port:UInt16;let local:Bool}
    struct Hints {var adverts=[Advert]();var denied=false}
    static let usual:UInt16=49152
    static func look() async->Hints {await MainActor.run{scenario == .silentPort ? Hints(adverts:[.init(port:58104,local:true)]) : Hints()}}
    static func order(_ hints:Hints,remembered:UInt16?)->[UInt16] {[usual]+hints.adverts.map(\.port)}
    static func remembered()->UInt16? {nil}
    static func remember(_ port:UInt16){}
}
@MainActor class FlightPath {
    enum Kind {case wifi,cellular,offline,other,unknown}
    var kind:Kind = [.changing,.stillBlocked,.lostAfterRestore,.cellularCheck].contains(scenario) ? .cellular : .wifi
    var hasCellular:Bool { kind == .cellular }
    var stages:[String]=[]
    func fact(_ name:String,_ value:String){}
    func mark(_ stage:String,_ mask:Int = -3,note:String?=nil){
        stages.append(stage)
        if stage=="waiting-off" { kind = .offline }
        if stage=="waiting-on" { kind = .cellular }
    }
}
@MainActor enum FlightAssets {
    enum Problem:Error {case wifi,mirror,denied; var fault:FlightFault {self == .wifi ? .supportWiFi : self == .mirror ? .download : .denied}}
    static var downloaded:URL?, source="test"
    static func discard(){trace.append("discard");if let downloaded {try? FileManager.default.removeItem(at:downloaded)}}
    static func prepare(progress:@escaping @Sendable (Int)->Void) async throws -> URL {
        trace.append("download")
        if scenario == .cancelledDownload {throw CancellationError()}
        if scenario == .assetsFailed {throw Problem.mirror}
        if scenario == .wifiRequired {throw Problem.wifi}
        progress(35)
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        downloaded=directory
        return directory
    }
    static func ticket(for request:Data) async throws -> Data {
        precondition(request == Data([42]))
        trace.append("ticket")
        if scenario == .ticketDenied {throw Problem.denied}
        if scenario == .cancelAfterTicket {withUnsafeCurrentTask{$0?.cancel()}}
        return Data([43])
    }
}
enum SessionNotices {static func requestIfNeeded()async{}}
struct FlightScene {let valid:Bool;var pid:Int32?;var reason:String?}
@MainActor class FlightDriver {
    private var closed = false
    func installedLabels() async -> [String]? { precondition(!closed); return nil }
    func installedImageStatus()async->Int32 {scenario == .invisibleImage ? 0 : 1}
    func close()async {closed = true; trace.append("driver-off")}
    func prepare()async {}
    func readPose()async->ScreenPose? {nil}
    func support()async->FlightSupport {
        switch scenario {
        case .inventoryFail: return .legacyInventory
        case .devOff: return .developerDisabled
        case .lateService:
            if !trace.contains("install"){return .missing}
            return trace.filter{$0=="route"}.count==2 ? .alreadyInstalled:.ready // Registers late.
        case .invisibleImage:return trace.contains("install") ? .ready:.missing
        case .refusedWrite:return .missing
        case .otherInstall,.lostReply: return trace.contains("install") ? .ready:.missing
        case .missing,.changedLater: return .missing
        case .ambiguousImage:return .unknown
        case .staleImage: return .alreadyInstalled
        case .unknownAfter: return trace.contains("install") ? .unknown:.missing
        case .noSecondWrite:return .missing
        case .approved,.wrongAppAfter,.ticketDenied,.cancelledDownload,.authMissing,.installFailure,.assetsFailed,.cancelAfterTicket:
            return trace.contains("install") ? .ready:.missing
        default:return .ready
        }
    }
    func appleRequest(_ dir:URL)async->Data? {
        trace.append("request");return scenario == .authMissing ? nil:Data([42])
    }
    func installSupport(_ dir:URL,ticket:Data)async->Int32 {
        precondition(ticket == Data([43]))
        trace.append("install")
        if scenario == .lostReply {return -5}
        if scenario == .refusedWrite {return -6}
        return scenario == .installFailure ? -1 : (scenario == .otherInstall ? 2 : 1)
    }
    struct Sweep {var port:UInt16?=nil;var tried=0,milliseconds=0;var answeredForAll=false}
    func stop(){}
    func sweep(skipping ports:[UInt16])async->Sweep {
        trace.append("search")
        return scenario == .movedPort ? Sweep(port:55021,tried:5870) : Sweep()
    }
    static var attempt=0
    func open(_ data:Data,port:UInt16)async->FlightAttempt {
        trace.append("open"); Self.attempt+=1
        let attempt=Self.attempt
        func result()->(FlightStage,FlightCause) {
            switch scenario {
            case .changing,.lostAfterRestore:return attempt<=2 ? (.dial,.refused):(.done,.none)
            case .stillBlocked,.refused,.cancelBeforeRetry,.cellularCheck:return (.dial,.refused)
            case .delayed:return attempt==1 ? (.dial,.timeout):(.done,.none)
            case .rejectedPair:return (.verify,.rejected)
            case .failureAfterVerify:return (.tunnel,.timeout)
            case .stalledOnce:return attempt==1 ? (.tunnel,.timeout):(.done,.none)
            case .stale:return (.verify,.identity)
            case .silentPort,.movedPort:return port==FlightPort.usual ? (.greeting,.timeout):(.done,.none)
            default:return (.done,.none)
            }
        }
        let r=result()
        return .at(r.0,r.1,port:port,ms:3)
    }
    func current(budget:Int)async->FlightScene? {
        trace.append("context")
        if [.unknownContext,.readerStalled].contains(scenario) || (scenario == .lostAfterRestore && trace.filter{$0=="context"}.count>1) {return nil}
        return front()
    }
    static var reopened=0
    func reopenContext()async->FlightScene? {
        trace.append("reopen");Self.reopened+=1
        // iOS held on to an old answer, and lets go of it on the second try.
        if scenario == .staleFront {return FlightScene(valid:true,pid:Self.reopened<2 ? 77:ProcessInfo.processInfo.processIdentifier)}
        return [.readerStalled,.wrongApp,.wrongAppAfter].contains(scenario) ? front():nil
    }
    private func front()->FlightScene {
        FlightScene(valid:true,pid:[.wrongApp,.wrongAppAfter,.staleFront].contains(scenario) ? 77:ProcessInfo.processInfo.processIdentifier)
    }
}
@MainActor class RecoveryTunnel {
    func close()async->Bool {trace.append("route-off");return true}
    var connected:Bool {scenario != .routeLost}
    let shared=false,displaced=false
    func progress()async->Int {0}
    func follow(_ port:UInt16)async {}
    func search(_ on:Bool)async {}
    func start(service:UInt16)async throws {
        trace.append("route")
        if scenario == .routeFails {throw FlightFault.vpnStart}
    }
}
@MainActor final class Startup {
    var app=MockApp(), phase:State = .idle, signedIn = scenario != .signedOut, brain=Brain.skydive, signingIn=false, pending=false
    var checking=false,checked=false,restoreData=false,link:FlightPath?,connector:FlightConnector?
    enum Follow {case retry, prepare, start}
    var follow:Follow?,tries=0,prepared=false,resume=false,stranger:Int32?,stuck=false,rejoins=0,spoken=0,lastApp:String?,outside:Int32=0,ask:Int?
    var needsPairing=false, installedHere=false,preparing=false,readyForLogin=false,supportStep:SupportStep = .idle
    var retiredReads=[String:Int](),recoveryCount=0
    var ticket=UUID(), tunnel:RecoveryTunnel?, driver:FlightDriver?
    var ticks=0, taps=0, events=0, switches=0, frames=0, rejected=0, latencies=[Int](), activeSeconds=0
    var launched=0.0, started=0.0, arriving=0.0,tapped=0.0,lastContext=0.0, lastAudit=0.0, revision=0, pid=0
    var watchdog:Task<Void,Never>?, call:Task<Void,Never>?
    var now:Double {ProcessInfo.processInfo.systemUptime}
    var status="",fault:FlightFault?,lastAnswer:String?, knownPhase="idle"
    var networkPrompt:NetworkPrompt = .none
    func cueOffline(_ words: String) {}
    func stopOfflineCue() {}
    func explain(_ problem:FlightFault?){fault=problem}
    func tick(_ id:UUID){ticks+=1}
    func audit(_ s:String){knownPhase=s;trace.append(s)}
    func present(_ id:UUID){trace.append("present");watchdog?.cancel()}
    func askFirst(_ id:UUID,path:FlightPath){preconditionFailure("only Control Center asks first")}
    func finish(_ problem:FlightFault?,code:String){fault=problem;audit(code);watchdog?.cancel()}
    func stop(){finish(nil,code:"stop")}
SWIFT
sed -n '/^    func start(){/,/^    private func present(_ id:UUID/p' iOS/App/FlightLive.swift | sed '$d' >> "$swiftfile"
echo '}' >> "$swiftfile"
cat iOS/App/StartGate.swift >> "$swiftfile"
cat >> "$swiftfile" <<'SWIFT'

@main struct Run {
    @MainActor static func main() async {
        let preparation: [SupportStep] = [.checking,.downloading(-1),.downloading(1),.downloading(50),
            .downloading(99),.downloading(100),.downloading(101),.connecting,.signing,.installing,.verifying]
        let values=preparation.compactMap(\.progress)
        precondition(SupportStep.idle.progress == nil && SupportStep.offer.progress == nil)
        precondition(preparation.allSatisfy { $0.busy && $0.title == "Preparing" })
        precondition(values.count==preparation.count && values==values.sorted())
        precondition(values.allSatisfy { $0>0 && $0<1 })
        // One process per group, because the stand-ins share one scenario.
        let wanted=CommandLine.arguments.dropFirst()
        if wanted.first=="--list" {print(Scenario.allCases.map{"\($0)"}.joined(separator:"\n"));return}
        for s in Scenario.allCases where wanted.contains("\(s)") {
            FlightDriver.attempt=0;FlightDriver.reopened=0
            trace=[];scenario=s
            let c=Startup()
            let setup:[Scenario]=[.lateService,.invisibleImage,.lostReply,.refusedWrite,.otherInstall,.approved,.unknownAfter,.preinstalled,.ticketDenied,.cancelledDownload,.authMissing,.installFailure,.noSecondWrite,.wrongAppAfter,.wifiRequired,.assetsFailed,.cancelAfterTicket]
            FlightAssets.downloaded=nil
            if setup.contains(s) {
                c.signedIn=false
                c.prepareControls()
                precondition(trace.isEmpty) // Cannot install without a previous offer.
                c.supportStep = .offer
                c.prepareControls()
            } else if [.goodCheck,.missing,.staleImage,.ambiguousImage].contains(s) {
                c.signedIn=false
                c.checkConnection()
            } else {c.start()}
            if s == .cancelBeforeRetry {
                while !trace.contains("open") {await Task.yield()}
                c.call?.cancel()
            }
            await c.call?.value
            precondition(c.needsPairing == (s == .rejectedPair))
            // Setup tries again by itself for what often passes, never for
            // what needs the owner, and not after it was cancelled.
            let again:Set<Scenario>=[.refused,.stillBlocked,.failureAfterVerify,.routeFails,.routeLost,.unknownContext,.lostAfterRestore]
            let never:Set<Scenario>=[.rejectedPair,.wifiRequired,.ticketDenied,.departed,.cancelBeforeRetry,.cancelledDownload,.developerOff,.stale,.good,.goodCheck,.locked,.signedOut,.unpaired,.micDenied]
            if again.contains(s) {precondition(c.follow == .retry && c.tries==1,"\(s) \(String(describing:c.follow))")}
            if never.contains(s) {precondition(c.follow == nil && c.tries==0,"\(s) \(String(describing:c.follow))")}
            if let url=FlightAssets.downloaded {
                // Kept for another try, and removed once iOS has the image.
                precondition(FileManager.default.fileExists(atPath:url.path) != c.checked)
                precondition(c.checked == trace.contains("discard"))
                try? FileManager.default.removeItem(at:url)
            }
            if setup.contains(s) {
                precondition(!trace.contains("present"))
                precondition(trace.filter{$0=="install"}.count<=1)
                // The download never waits behind our own VPN.
                if let route=trace.firstIndex(of:"route") {precondition(trace.firstIndex(of:"download")!<route)}
                switch s {
                case .lateService:precondition(c.checked && trace.filter{$0=="route"}.count==3)
                case .invisibleImage:precondition(!c.checked && trace.filter{$0=="route"}.count==4 && c.fault==FlightFault.settling)
                case .lostReply:
                    precondition(!c.installedHere && c.checked && trace.contains("driver-off") && c.link?.stages.contains("verified-after-refresh")==true)
                case .refusedWrite:
                    precondition(!c.checked && trace.contains("driver-off") && c.link?.stages.contains("install-declined")==true)
                case .otherInstall:precondition(c.checked && !c.installedHere && c.link?.stages.contains("image-arrived-elsewhere")==true)
                case .approved:
                    precondition(c.installedHere && c.checked && c.readyForLogin)
                    precondition(trace == ["opening","pairing","download","route","open","connected","request","ticket","install","driver-off","route-off","route","open","connected","context","discard","check-passed"])
                case .preinstalled:precondition(!trace.contains("request") && c.checked)
                case .wifiRequired:precondition(!trace.contains("route") && !c.checked && c.fault==FlightFault.supportWiFi)
                case .wrongAppAfter:precondition(trace.contains("install") && c.checked && c.stranger==77)
                case .unknownAfter,.noSecondWrite:precondition(trace.contains("install") && !c.checked)
                case .cancelledDownload:precondition(!trace.contains("route") && !c.checked && c.fault==nil)
                case .assetsFailed:precondition(!trace.contains("route") && !c.checked && c.fault==FlightFault.download && c.fault?.trace != nil)
                case .authMissing:precondition(!trace.contains("ticket") && !c.checked && c.fault==FlightFault.request)
                case .ticketDenied,.cancelAfterTicket:precondition(!trace.contains("install") && !c.checked)
                case .installFailure:precondition(!trace.contains("driver-off") && trace.contains("install") && !c.checked)
                default:fatalError()
                }
            } else if s == .changing {
                precondition(trace == ["opening","pairing","route","open","open","open","connected","context","context","present"])
                precondition(c.link?.stages.contains("restored")==true && !c.restoreData)
            } else if s == .delayed {
                precondition(trace == ["opening","pairing","route","open","open","connected","context","present"])
            } else if s == .silentPort {
                // The usual port accepts and stays silent. Bonjour names another.
                precondition(trace == ["opening","pairing","route","open","open","connected","context","present"])
            } else if s == .movedPort {
                precondition(trace == ["opening","pairing","route","open","search","open","connected","context","present"])
            } else if s == .stalledOnce {
                precondition(trace == ["opening","pairing","route","open","driver-off","route-off","route","open","connected","context","present"])
            } else if s == .readerStalled {
                precondition(trace == ["opening","pairing","route","open","connected","context","reopen","present"])
            } else if s == .staleFront {
                precondition(trace.suffix(4) == ["context","reopen","reopen","present"] && c.stranger==nil && c.link?.stages.last=="picker")
                precondition(c.link?.stages.contains("front")==true)
            } else if s == .wrongApp {
                // iOS says this app is active, so a lookup that insists on
                // another one doesn't stop the call.
                precondition(trace.last=="present" && c.stranger==77 && c.link?.stages.contains("front-differs")==true && c.fault==nil)
            } else if s == .good {
                precondition(trace == ["opening","pairing","route","open","connected","context","present"])
            } else {
                precondition(!trace.contains("present"))
                switch s {
                case .missing,.changedLater:precondition(c.supportStep == .checking && c.follow == .prepare && c.prepared && c.resume == (s == .changedLater) && !trace.contains("download") && trace.last=="setup-needed")
                case .devOff,.inventoryFail,.ambiguousImage,.staleImage:precondition(c.supportStep == .idle && !trace.contains("download") && trace.last=="setup-stopped")
                case .locked,.signedOut,.unpaired,.micDenied: precondition(trace.isEmpty)
                case .refused:
                    precondition(trace == ["opening","pairing","route","open","open","search","connection-failed"])
                    precondition(c.fault==FlightFault.notFound && c.fault?.trace?.contains("refused")==true)
                case .stillBlocked:precondition(c.restoreData && trace.filter{$0=="open"}.count==3 && c.fault==FlightFault.notFound)
                case .cellularCheck:precondition(c.restoreData && c.link?.stages.contains("waiting-off")==true)
                case .rejectedPair:precondition(trace.filter{$0=="open"}.count==1 && c.fault==FlightFault.pairingRejected)
                case .stale:precondition(trace.filter{$0=="open"}.count==1 && c.fault==FlightFault.identity)
                case .failureAfterVerify:precondition(trace.filter{$0=="open"}.count==3 && trace.filter{$0=="route"}.count==3 && c.fault==FlightFault.tunnel)
                case .developerOff:precondition(!trace.contains("open") && c.fault==FlightFault.developerMode)
                case .cancelBeforeRetry:precondition(trace.last=="stop" && trace.filter{$0=="open"}.count==1)
                case .routeLost:precondition(trace.last=="connection-failed" && !trace.contains("open") && c.fault==FlightFault.vpnLost)
                case .lostAfterRestore:precondition(trace.last=="context-unavailable" && trace.filter{$0=="context"}.count==2 && trace.contains("reopen"))
                case .goodCheck:precondition(trace.last=="check-passed" && c.checked)
                case .routeFails: precondition(trace.last=="connection-failed" && c.fault==FlightFault.vpnStart && !trace.contains("open"))
                case .unknownContext: precondition(trace.last=="context-unavailable" && c.fault==FlightFault.foreground)
                case .departed: precondition(trace.last=="stop")
                default: fatalError()
                }
            }
            print("PASS",s,trace.joined(separator:" > "))
        }
    }
}
SWIFT
swiftc -swift-version 5 -parse-as-library iOS/App/{Brain,FlightOpening,FlightFault,FlightSupport,FlightConnector,ScreenPose,LaunchName,WakeWordEngine,UserMemory,AppNameMatcher,InstalledAppCatalog}.swift "$swiftfile" -o "$work/start-check"
# Most of the time is spent in real waits, so run the scenarios side by side.
"$work/start-check" --list > "$work/list"
xargs -P 2 -I{} sh -c '"$1" "$2" 2>&1 || echo "FAIL $2"' _ "$work/start-check" {} < "$work/list" > "$work/results"
sort "$work/results"
[[ "$(grep -c '^PASS' "$work/results")" == "$(wc -l < "$work/list" | tr -d ' ')" ]]
