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
enum Scenario:CaseIterable { case signedOut, unpaired, micDenied, locked, routeFails, departed, refused, unknownContext, wrongApp, good, changing, stillBlocked, delayed, stale, rejectedPair, failureAfterVerify, goodCheck, routeLost, cancelBeforeRetry, lostAfterRestore, missing, staleImage, ambiguousImage, approved, preinstalled, unknownAfter, changedLater, ticketDenied, cancelledDownload, authMissing, installFailure, noSecondWrite, wrongAppAfter, wifiRequired, assetsFailed, cancelAfterTicket, otherInstall, inventoryFail, devOff, lostReply, refusedWrite, lateService, invisibleImage }
@MainActor var scenario=Scenario.good
@MainActor var trace:[String]=[]
enum State { case active, inactive, foregroundActive, idle, waking, denied, ok }
struct RecoveryError:Error { var localizedDescription:String
    static let vpnStop=RecoveryError(localizedDescription:"vpn stop")
    static let vpn=RecoveryError(localizedDescription:"vpn down")
}
struct GlideError:Error { var message:String; init(_ s:String){message=s} }
struct UIWindowScene {var activationState:State = .foregroundActive; var screen=Screen()}
struct Screen {var bounds:CGRect = .zero}
@MainActor struct MockApp {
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
@MainActor class FlightPath {
    enum Kind {case wifi,cellular,offline,unknown}
    var kind:Kind = [.changing,.stillBlocked,.lostAfterRestore,.wifiRequired].contains(scenario) ? .cellular : .wifi
    var stages:[String]=[]
    func mark(_ stage:String,_ mask:Int = -3){
        stages.append(stage)
        if stage=="waiting-off" { kind = .offline }
        if stage=="waiting-on" { kind = .cellular }
    }
}
@MainActor enum FlightAssets {
    static var downloaded:URL?
    static func prepare(progress:@escaping @Sendable (Int)->Void) async throws -> URL {
        trace.append("download")
        if scenario == .cancelledDownload {throw CancellationError()}
        if scenario == .assetsFailed {throw SupportIssue.service}
        progress(35)
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        downloaded=directory
        return directory
    }
    static func ticket(for request:Data) async throws -> Data {
        precondition(request == Data([42]))
        trace.append("ticket")
        if scenario == .ticketDenied {throw SupportIssue.authorization}
        if scenario == .cancelAfterTicket {withUnsafeCurrentTask{$0?.cancel()}}
        return Data([43])
    }
}
enum SessionNotices {static func requestIfNeeded()async{}}
struct Front {let valid:Bool;let pid:Int32}
@MainActor class FlightDriver {
    func installedImageStatus()async->Int32 {scenario == .invisibleImage ? 0 : 1}
    func close()async {trace.append("driver-off")}
    func support()async->FlightSupport {
        switch scenario {
        case .inventoryFail: return .legacyInventory
        case .devOff: return .developerDisabled
        case .lateService:
            if !trace.contains("install"){return .missing}
            return trace.filter{$0=="route"}.count==2 ? .alreadyInstalled:.ready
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
    var attempt=0
    func open(_ data:Data)async->FlightOpening {
        trace.append("open"); attempt+=1
        switch scenario {
        case .changing,.lostAfterRestore:return attempt<=2 ? .refused:.ready
        case .stillBlocked,.refused,.cancelBeforeRetry:return .refused
        case .delayed:return attempt==1 ? .timeout:.ready
        case .rejectedPair:return .pairing
        case .failureAfterVerify:return .transport
        case .stale:return .identity
        default:return .ready
        }
    }
    func current(budget:Int)async->Front? {
        trace.append("context");if scenario == .unknownContext || (scenario == .lostAfterRestore && trace.filter{$0=="context"}.count>1) {return nil}
        return Front(valid:true,pid:[.wrongApp,.wrongAppAfter].contains(scenario) ? -1:ProcessInfo.processInfo.processIdentifier)
    }
}
@MainActor class RecoveryTunnel {
    func close()async->Bool {trace.append("route-off");return true}
    var connected:Bool {scenario != .routeLost}
    func progress()async->Int {0}
    func start()async throws {
        trace.append("route")
        if scenario == .routeFails {throw RecoveryError(localizedDescription:"vpn unavailable")}
    }
}
@MainActor final class Startup {
    var app=MockApp(), phase:State = .idle, signedIn = scenario != .signedOut, signingIn=false, pending=false
    var checking=false,checked=false,restoreData=false,link:FlightPath?
    var needsPairing=false, installedHere=false,preparing=false,readyForLogin=false,supportStep:SupportStep = .idle
    var retiredReads=[String:Int](),recoveryCount=0
    var ticket=UUID(), tunnel:RecoveryTunnel?, driver:FlightDriver?
    var ticks=0, taps=0, events=0, switches=0, frames=0, rejected=0, latencies=[Int](), activeSeconds=0
    var launched=0.0, started=0.0, lastContext=0.0, lastAudit=0.0, revision=0, pid=0
    var watchdog:Task<Void,Never>?, call:Task<Void,Never>?
    var now:Double {ProcessInfo.processInfo.systemUptime}
    var unavailable="unknown", status="", error:String?,lastAnswer:String?, knownPhase="idle"
    func tick(_ id:UUID){ticks+=1}
    func audit(_ s:String){knownPhase=s;trace.append(s)}
    func present(_ id:UUID){trace.append("present");watchdog?.cancel()}
    func finish(_ msg:String?,code:String){error=msg;audit(code);watchdog?.cancel()}
    func stop(){finish("cancelled",code:"stop")}
SWIFT
sed -n '/^    func start(){/,/^    private func present(_ id:UUID){/p' iOS/App/FlightLive.swift | sed '$d' >> "$swiftfile"
echo '}' >> "$swiftfile"
cat iOS/App/StartGate.swift >> "$swiftfile"
cat >> "$swiftfile" <<'SWIFT'

@main struct Run {
    @MainActor static func main() async {
        let preparation: [SupportStep] = [.checking,.downloading(-1),.downloading(1),.downloading(50),
            .downloading(99),.downloading(100),.downloading(101),.signing,.installing,.verifying]
        let values=preparation.compactMap(\.progress)
        precondition(SupportStep.idle.progress == nil && SupportStep.offer.progress == nil)
        precondition(preparation.allSatisfy { $0.busy && $0.title == "Preparing" })
        precondition(values.count==preparation.count && values==values.sorted())
        precondition(values.allSatisfy { $0>0 && $0<1 })
        for s in Scenario.allCases {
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
            if let url=FlightAssets.downloaded {precondition(!FileManager.default.fileExists(atPath:url.path))}
            if setup.contains(s) {
                precondition(!trace.contains("present"))
                precondition(trace.filter{$0=="install"}.count<=1)
                switch s {
                case .lateService:precondition(c.checked && trace.filter{$0=="route"}.count==3)
                case .invisibleImage:precondition(!c.checked && trace.filter{$0=="route"}.count==3)
                case .lostReply:
                    precondition(!c.installedHere && c.checked && trace.contains("driver-off") && c.link?.stages.contains("verified-after-refresh")==true)
                case .refusedWrite:
                    precondition(!c.checked && trace.contains("driver-off") && c.link?.stages.contains("install-declined")==true)
                case .otherInstall:precondition(c.checked && !c.installedHere && c.link?.stages.contains("image-arrived-elsewhere")==true)
                case .approved:
                    precondition(c.installedHere && c.checked && c.readyForLogin)
                    precondition(trace == ["opening","pairing","route","open","connected","download","request","ticket","install","driver-off","route-off","route","open","connected","context","check-passed"])
                case .preinstalled:precondition(!trace.contains("download") && c.checked)
                case .wifiRequired:precondition(!trace.contains("download") && !c.checked)
                case .wrongAppAfter,.unknownAfter,.noSecondWrite:precondition(trace.contains("install") && !c.checked)
                case .cancelledDownload,.authMissing,.assetsFailed:precondition(!trace.contains("ticket") && !c.checked)
                case .ticketDenied,.cancelAfterTicket:precondition(!trace.contains("install") && !c.checked)
                case .installFailure:precondition(!trace.contains("driver-off") && trace.contains("install") && !c.checked)
                default:fatalError()
                }
            } else if s == .changing {
                precondition(trace == ["opening","pairing","route","open","open","open","connected","context","context","present"])
                precondition(c.link?.stages.contains("restored")==true && !c.restoreData)
            } else if s == .delayed {
                precondition(trace == ["opening","pairing","route","open","open","connected","context","present"])
            } else if s == .good {
                precondition(trace == ["opening","pairing","route","open","connected","context","present"])
            } else {
                precondition(!trace.contains("present"))
                switch s {
                case .missing,.changedLater:precondition(c.supportStep == .offer && !trace.contains("download") && trace.last=="setup-needed")
                case .devOff,.inventoryFail,.ambiguousImage,.staleImage:precondition(c.supportStep == .idle && !trace.contains("download") && trace.last=="setup-stopped")
                case .locked,.signedOut,.unpaired,.micDenied: precondition(trace.isEmpty)
                case .refused:
                    precondition(trace == ["opening","pairing","route","open","open","connection-failed"])
                    precondition(c.error == FlightOpening.refused.message)
                case .stillBlocked:precondition(c.restoreData && trace.filter{$0=="open"}.count==4)
                case .rejectedPair,.failureAfterVerify,.stale:precondition(trace.filter{$0=="open"}.count==1)
                case .cancelBeforeRetry:precondition(trace.last=="stop" && trace.filter{$0=="open"}.count==1)
                case .routeLost:precondition(trace.last=="connection-failed" && !trace.contains("open"))
                case .lostAfterRestore:precondition(trace.last=="context-unavailable" && trace.filter{$0=="context"}.count==2)
                case .goodCheck:precondition(trace.last=="check-passed" && c.checked)
                case .routeFails: precondition(trace.last=="connection-failed" && c.error=="vpn unavailable" && !trace.contains("open"))
                case .wrongApp,.unknownContext: precondition(trace.last=="context-unavailable")
                case .departed: precondition(trace.last=="stop")
                default: fatalError()
                }
            }
            print("PASS",s,trace.joined(separator:" > "))
        }
    }
}
SWIFT
swiftc -swift-version 5 -parse-as-library iOS/App/FlightOpening.swift iOS/App/FlightSupport.swift "$swiftfile" -o "$work/start-check"
"$work/start-check"
