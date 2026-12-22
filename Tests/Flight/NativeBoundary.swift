// Offline host only. The test builds this with the real TestRun implementation.
// No native framework, developer connection, pairing or actual input is used.
#if !os(macOS)
#error("This test double must never ship on a phone")
#endif
import Foundation
private var nextReply:String?
private var failure:(Int32,Int32)?
private var sends=0, frees=0, opens=[UInt16]()
struct FlightReach {var stage:Int32=0,cause:Int32=0,stage_ms:UInt32=0,total_ms:UInt32=0}
func flight_reach_open(_ port:UInt16,_ bytes:UnsafePointer<UInt8>?,_ count:Int,_ stop:UnsafePointer<UInt8>?,_ out:inout FlightReach)->OpaquePointer? {
    precondition(bytes != nil && count==1 && stop?.pointee==0)
    opens.append(port)
    if let failure {out=FlightReach(stage:failure.0,cause:failure.1,stage_ms:3,total_ms:4003);return nil}
    out=FlightReach(total_ms:151)
    return OpaquePointer(bitPattern:1)
}
func rr_flag_raise(_ flag:UnsafeMutablePointer<UInt8>){flag.pointee=1}
func rr_device_stop_at(_ device:OpaquePointer,_ stop:UnsafePointer<UInt8>){}
func rr_device_bare_inputs(_ device:OpaquePointer,_ enable:Bool){}
func rr_device_close(_ device:OpaquePointer){}
func rr_string_free(_ result:UnsafeMutablePointer<CChar>){frees+=1;free(result)}
func rr_device_tap(_ device:OpaquePointer,_ x:Double,_ y:Double)->UnsafeMutablePointer<CChar>? {
    sends+=1
    return nextReply.flatMap{strdup($0)}
}
@main struct BoundaryChecks {
    static func main() {
        // stage, cause, meaning, try another port, reopen the route
        let samples:[(Int32,Int32,FlightOpening,Bool,Bool)]=[
            (2,1,.refused,true,false),(2,2,.timeout,true,false),(2,3,.unreachable,true,false),(2,10,.unreachable,true,false),
            (2,13,.local,false,false),(3,2,.silent,true,false),(3,4,.silent,true,false),(3,7,.silent,true,false),
            (1,5,.pairing,false,false),(4,5,.pairing,false,false),(4,6,.identity,false,false),
            (4,2,.verification,false,true),(4,4,.verification,false,true),(5,2,.listener,false,true),
            (6,1,.transport,false,true),(7,2,.transport,false,true),(8,2,.discovery,false,true),
            (4,11,.locked,false,false),(5,12,.developerMode,false,false),(3,8,.stopped,false,false),
            (0,9,.local,false,false),(0,0,.local,false,false),(99,2,.local,false,false),(3,99,.silent,true,false)
        ]
        for (stage,cause,expected,door,again) in samples {
            let mock=TestRun()
            failure=(stage,cause)
            let attempt=mock.connect(Data([1]),port:58104)
            precondition(attempt.opening==expected,"\(stage) \(cause) \(attempt.opening)")
            precondition(expected.wrongDoor==door && expected.stalled==again && attempt.port==58104)
            precondition(mock.send(CGPoint(x:0.5,y:0.5)) == .failed)
            mock.close()
        }
        precondition(opens==Array(repeating:58104,count:samples.count) && sends==0)
        print("Passed \(samples.count) native outcomes, including a listener that never answers.")
        failure=nil;frees=0
        let run=TestRun()
        let point=CGPoint(x:0.5,y:0.5)
        precondition(run.send(point) == .failed)
        precondition(run.connect(Data([1]),port:49152).opening == .ready)
        precondition(run.connect(Data([1]),port:49152).opening == .local) // Never replace a live link.
        precondition(run.send(CGPoint(x:0,y:0)) == .failed && sends==0)
        nextReply = #"{"ok":true,"ms":53,"reconnected":false}"#
        precondition(run.send(point) == .accepted)
        nextReply = #"{"ok":false,"error":"failed"}"#
        precondition(run.send(point) == .failed)
        nextReply = "malformed"
        precondition(run.send(point) == .unreadable)
        nextReply = nil
        precondition(run.send(point) == .unreadable)
        run.close()
        precondition(run.send(point) == .failed)
        precondition(sends==4 && frees==3)
        print("Passed real TestRun.send boundary with four returns, no retries and three buffer releases.")
    }
}
