// Offline host only. The test builds this with the real TestRun implementation.
// No native framework, developer connection, pairing or actual input is used.
#if !os(macOS)
#error("This test double must never ship on a phone")
#endif
import Foundation
private var nextReply:String?
private var failureText:String?
private var sends=0, frees=0
func rr_device_open(_ host:String,_ port:Int,_ bytes:UnsafePointer<UInt8>?,_ count:Int,_ failure:inout UnsafeMutablePointer<CChar>?)->OpaquePointer? {
    if let failureText {failure=strdup(failureText);return nil}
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
        let samples:[(String,FlightOpening,Bool)]=[
            ("RemotePairing port: Connection refused (os error 61)",.refused,true),
            ("RemotePairing port: Network is unreachable",.unreachable,true),
            ("RemotePairing address didn't respond",.timeout,true),
            ("handshake: Early EOF",.closed,true),
            ("this pairing doesn't hold the device's key",.pairing,false),
            ("the device doesn't accept this pairing: it proved itself and refused it",.pairing,false),
            ("not the device this pairing was made with",.identity,false),
            ("the pairing couldn't be verified: server closed",.verification,false),
            ("tunnel listener: error",.listener,false),
            ("tunnel port 99999: connection refused",.transport,false),
            ("tunnel: failed",.transport,false),
            ("RSD handshake: unknown",.discovery,false),
            ("timed out",.unknown,false),
            ("no runtime",.local,false)
        ]
        for (error,expected,retry) in samples {
            let mock=TestRun()
            failureText=error+" secret-canary"
            if error=="timed out" {failureText=error}
            precondition(!mock.connect(Data([1])))
            precondition(mock.opening == expected && mock.opening.canRetry == retry)
            precondition(!mock.opening.message.contains("secret-canary"))
            mock.close()
        }
        precondition(frees==samples.count && sends==0)
        print("Passed \(frees) startup classifications including release of every error buffer.")
        failureText=nil;frees=0
        let run=TestRun()
        let point=CGPoint(x:0.5,y:0.5)
        precondition(run.send(point) == .failed)
        precondition(run.connect(Data([1])))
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
