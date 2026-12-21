#if !os(macOS)
#error("Developer file tests are host-only")
#endif
import Foundation

private typealias Assets = FlightAssets
private typealias Problem = FlightAssets.Problem

/// This protocol intercepts every transport test. Only the explicit
/// --download run at the end uses an unmodified URLSession.
private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let mode = request.value(forHTTPHeaderField: "Fixture")!
        if mode == "stall" { return }
        let status = mode == "forbidden" ? 403 : mode == "redirect" ? 307 : 200
        let headers = mode == "long" ? ["Content-Length":"5"] : [:]
        let url = mode == "wrong-source" ? URL(string:"https://example.invalid/")! : request.url!
        let response = HTTPURLResponse(url:url,statusCode:status,httpVersion:"HTTP/1.1",headerFields:headers)!
        client?.urlProtocol(self, didReceive:response, cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self, didLoad:Data("test".utf8))
        if mode == "overflow" {client?.urlProtocol(self,didLoad:Data([1]))}
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class Observations: @unchecked Sendable {
    private let lock = NSLock()
    private var updates = [Int]()
    func append(_ value: Int) { lock.withLock { updates.append(value) } }
    var all: [Int] { lock.withLock { updates } }
}

@main enum AssetTests {
    static func main() async throws {
        try checkTickets()
        try checkManifest()
        try await checkNetworkLimits()
        try await checkStaging()
        if CommandLine.arguments.contains("--download") {
            let progress=Observations()
            let started=Date()
            let path=try await Assets.prepare { progress.append($0) }
            defer {try? FileManager.default.removeItem(at:path)}
            try verifyDirectory(path, progress)
            print("Verified five HTTPS payloads in \(Int(Date().timeIntervalSince(started)*1000)) ms. No Apple ticket requested.")
        }
    }

    private static func xml(_ object:Any)throws -> Data{
        try PropertyListSerialization.data(fromPropertyList:object,format:.xml,options:0)
    }
    private static func reject(_ error:Problem, _ action:()throws->Void) throws {
        do {try action(); fatalError("Missing validation error")}
        catch let issue as Problem {precondition(issue==error)}
    }
    private static func checkTickets() throws {
        let prefix = Data("STATUS=0&MESSAGE=SUCCESS&REQUEST_STRING=".utf8)
        let value = Data(repeating:42,count:128)
        for key in ["Cryptex1,Ticket","ApImg4Ticket"] {
            let reply=try Assets.parseTicket(prefix+xml([key:value]))
            precondition(reply==value)
        }
        let synthetic=try xml(["@Cryptex1,Ticket":true,"Cryptex1,Nonce":Data([1]),"Cryptex1,UDID":Data([2])])
        let req=try Assets.ticketRequest(synthetic)
        precondition(req.url?.absoluteString=="https://gs.apple.com/TSS/controller?action=2")
        precondition(req.httpMethod=="POST" && req.httpBody==synthetic && !req.allowsCellularAccess)
        precondition(req.value(forHTTPHeaderField:"User-Agent")=="InetURL/1.0")
        precondition(req.value(forHTTPHeaderField:"Content-Type")=="text/xml; charset=\"utf-8\"")
        for bad in [Data(),try xml(["Cryptex1,Nonce":value]),Data(repeating:1,count:Assets.ticketLimit+1)] {
            try reject(.request){_ = try Assets.ticketRequest(bad)}
        }
        let badResponses:[Data] = [Data(),Data("OK".utf8),prefix, prefix+Data("<html>Error</html>".utf8),
                    prefix+prefix, prefix+(try xml(["ticket":value])),
                    prefix+(try xml(["Cryptex1,Ticket":"invalid"])),
                    prefix+(try xml(["Cryptex1,Ticket":Data()])),
                    prefix+(try xml(["ApImg4Ticket":value]))+Data("junk".utf8),
                    prefix+(try xml(["Cryptex1,Ticket":Data(repeating:1,count:262145)]))]
        for bad in badResponses {
            try reject(.malformed){_ = try Assets.parseTicket(bad)}
        }
        try reject(.oversized){_ = try Assets.parseTicket(Data(repeating:0,count:Assets.ticketLimit+1))}
        try reject(.denied){_ = try Assets.parseTicket(Data("STATUS=94&MESSAGE=private".utf8)+prefix)}
        print("Passed simulated Apple ticket acceptance, denial, endpoint, malformed and size checks.")
    }
    private static func checkManifest() throws {
        func manifest(build:String="27C47",path:String="Image.dmg",length:Int=48,copies:Int=1)throws ->Data{
            let values = Dictionary(uniqueKeysWithValues: Assets.payloads.map { file in
                (file.key,["Info":["Path":file.name=="Image.dmg" ? path:file.name],
                           "Digest":Data(repeating:0,count:length)] as [String:Any])
            })
            let identity:[String:Any]=["Info":["Variant":"iOS Customer Developer Disk Image Cryptex"],"Manifest":values]
            return try xml(["ProductBuildVersion":build,"BuildIdentities":Array(repeating:identity,count:copies)])
        }
        let valid=try Assets.manifestDigests(manifest())
        precondition(valid.count==4)
        for bad in [try manifest(build:"other"),try manifest(copies:0),try manifest(copies:2),
                    try manifest(length:47),try manifest(path:"../Image.dmg"),try manifest(path:"/Image.dmg")] {
            try reject(.integrity){_ = try Assets.manifestDigests(bad)}
        }
        for file in [Assets.manifest]+Assets.payloads {
            let req=Assets.assetRequest(file)
            precondition(req.url?.absoluteString=="https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/03e4af735b4aed4139404f1ca3ad708033abca5a/PersonalizedImages/Xcode_iOS_DDI_Cryptex/"+file.name)
            precondition(req.httpMethod=="GET" && req.httpBody==nil && !req.allowsCellularAccess)
        }
        print("Passed build, identity, flat-path, digest length and mirror request checks.")
    }

    private static func checkNetworkLimits() async throws {
        @Sendable func check(_ sample:String) async throws -> Data {
            var request=Assets.assetRequest(Assets.manifest)
            request.setValue(sample, forHTTPHeaderField:"Fixture")
            let config=Assets.configuration()
            precondition(config.httpCookieStorage==nil && !config.httpShouldSetCookies && config.urlCache==nil)
            precondition(!config.allowsCellularAccess && config.urlCredentialStorage==nil)
            config.protocolClasses=[FixtureProtocol.self]
            config.timeoutIntervalForResource=2
            return try await Assets.Transfer(limit:4,failure:.mirror).fetch(request,using:config)
        }
        let valid=try await check("normal")
        precondition(valid==Data("test".utf8))
        for (sample,expected) in [("long",Problem.oversized),("overflow",.oversized),
                                  ("forbidden",.mirror),("redirect",.mirror),("wrong-source",.mirror)] {
            do {_ = try await check(sample); fatalError("Accepted "+sample)}
            catch let problem as Problem { precondition(problem==expected) }
        }
        let inFlight=Task {try await check("stall")}
        try await Task.sleep(for:.milliseconds(50))
        inFlight.cancel()
        do {_ = try await inFlight.value; fatalError("Missing cancellation")} catch is CancellationError {}
        print("Passed simulated stream caps, URL and status checks, ephemeral settings and in-flight cancellation.")
    }
    private static func verifyDirectory(_ path:URL,_ progress:Observations)throws {
        let fm=FileManager.default
        precondition(UUID(uuidString:path.lastPathComponent) != nil)
        let attrs=try fm.attributesOfItem(atPath:path.path)
        precondition(attrs[.posixPermissions] as? Int == 0o700)
        let files=try fm.contentsOfDirectory(atPath:path.path)
        precondition(Set(files)==Set(([Assets.manifest]+Assets.payloads).map(\.name)))
        precondition(progress.all.first==0 && progress.all.last==100 && progress.all==progress.all.sorted())
    }
    private static func checkStaging() async throws {
        let fm=FileManager.default
        let parent=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:parent,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:parent) }
        func empty() throws {let files=try fm.contentsOfDirectory(atPath:parent.path);precondition(files.isEmpty)}
        do {
            _ = try await Assets.stage(in:parent,progress:{_ in}) { file,_ in
                Data(repeating:0,count:file.size)
            }
            fatalError("Accepted unpinned manifest")
        } catch Problem.integrity {}
        try empty()
        do {
            _ = try await Assets.stage(in:parent,progress:{_ in}) { _,_ in throw CancellationError() }
            fatalError("Ignored cancellation")
        } catch is CancellationError {}
        try empty()
        print("Passed untrusted manifest and cancellation cleanup checks.")
        guard let dir=ProcessInfo.processInfo.environment["FLIGHT_TEST_ASSETS"] else { return }
        let root=URL(fileURLWithPath:dir,isDirectory:true)
        for mode in ["cancel","corrupt","success"] {
            let progress=Observations()
            do {
                let folder=try await Assets.stage(in:parent,progress:{ progress.append($0) }) { file,received in
                    var bytes=try Data(contentsOf:root.appendingPathComponent(file.name))
                    if file.name=="Image.dmg" {
                        if mode=="cancel" { throw CancellationError() }
                        if mode=="corrupt" {bytes[0] ^= 1}
                    }
                    received(bytes.count)
                    return bytes
                }
                precondition(mode=="success")
                try verifyDirectory(folder, progress)
                try fm.removeItem(at:folder)
            } catch Problem.integrity { precondition(mode=="corrupt") }
              catch is CancellationError { precondition(mode=="cancel") }
            try empty()
        }
        print("Passed Xcode 27C47 payloads, one-bit image corruption and partial-folder cleanup.")
    }
}
