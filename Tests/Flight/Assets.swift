#if !os(macOS)
#error("Developer file tests are host-only")
#endif
import Foundation
import CryptoKit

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
        let status = mode == "forbidden" ? 403 : mode == "redirect" ? 307 : mode.hasPrefix("range") ? 206 : 200
        let headers = mode == "long" ? ["Content-Length":"5"] : mode == "range" ? ["Content-Range":"bytes 2-3/4"] :
            mode == "range-wrong" ? ["Content-Range":"bytes 0-1/4"] : [:]
        let url = mode == "wrong-source" ? URL(string:"https://example.invalid/")! : request.url!
        let response = HTTPURLResponse(url:url,statusCode:status,httpVersion:"HTTP/1.1",headerFields:headers)!
        client?.urlProtocol(self, didReceive:response, cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self, didLoad:Data((mode.hasPrefix("range") ? "st" : "test").utf8))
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
        try await checkSources()
        try await checkStaging()
        if CommandLine.arguments.contains("--download") {
            let progress=Observations()
            let started=Date()
            let path=try await Assets.prepare { progress.append($0) }
            try verifyDirectory(path, progress)
            let again=Observations()
            let same=try await Assets.prepare { again.append($0) }
            precondition(same==path && Assets.source=="saved copy")
            Assets.discard()
            precondition(!FileManager.default.fileExists(atPath:path.path))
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
            for source in Assets.sources {
                let req=Assets.assetRequest(file,from:source,after:7)
                precondition(req.url?.scheme=="https" && req.url?.absoluteString.contains("03e4af735b4aed4139404f1ca3ad708033abca5a")==true)
                precondition(req.url?.lastPathComponent==file.name && req.value(forHTTPHeaderField:"Range")=="bytes=7-")
                precondition(!req.allowsCellularAccess && req.httpBody==nil)
            }
            let req=Assets.assetRequest(file)
            precondition(req.value(forHTTPHeaderField:"Range")==nil)
            precondition(req.url?.absoluteString=="https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/03e4af735b4aed4139404f1ca3ad708033abca5a/PersonalizedImages/Xcode_iOS_DDI_Cryptex/"+file.name)
            precondition(req.httpMethod=="GET" && req.httpBody==nil && !req.allowsCellularAccess)
        }
        print("Passed build, identity, flat-path, digest length and mirror request checks.")
    }

    private static func checkNetworkLimits() async throws {
        @Sendable func check(_ sample:String,resume:Data=Data()) async throws -> Data {
            var request=Assets.assetRequest(Assets.manifest)
            request.setValue(sample, forHTTPHeaderField:"Fixture")
            let config=Assets.configuration()
            precondition(config.httpCookieStorage==nil && !config.httpShouldSetCookies && config.urlCache==nil)
            precondition(!config.allowsCellularAccess && config.urlCredentialStorage==nil)
            config.protocolClasses=[FixtureProtocol.self]
            config.timeoutIntervalForResource=2
            return try await Assets.Transfer(limit:4,failure:.mirror,resume:resume).fetch(request,using:config)
        }
        let valid=try await check("normal")
        precondition(valid==Data("test".utf8))
        for (sample,expected) in [("long",Problem.oversized),("overflow",.oversized),
                                  ("forbidden",.mirror),("redirect",.mirror),("wrong-source",.mirror)] {
            do {_ = try await check(sample); fatalError("Accepted "+sample)}
            catch let problem as Problem { precondition(problem==expected) }
        }
        // Continue a partial file, or take the whole file if the server sends it.
        let resumed=try await check("range",resume:Data("te".utf8)), whole=try await check("normal",resume:Data("te".utf8))
        precondition(resumed==Data("test".utf8) && whole==Data("test".utf8))
        for (sample,resume) in [("range",Data()),("range-wrong",Data("te".utf8)),("range",Data("t".utf8))] {
            do {_ = try await check(sample,resume:resume); fatalError("Accepted a mismatched range")}
            catch Problem.mirror {}
        }
        let inFlight=Task {try await check("stall")}
        try await Task.sleep(for:.milliseconds(50))
        inFlight.cancel()
        do {_ = try await inFlight.value; fatalError("Missing cancellation")} catch is CancellationError {}
        print("Passed simulated stream caps, URL and status checks, ephemeral settings and in-flight cancellation.")
    }
    private actor Calls {
        var hosts=[String](),ranges=[Int]()
        func add(_ request:URLRequest,_ resume:Data){hosts.append(request.url?.host() ?? "");ranges.append(resume.count)}
    }
    private static func checkSources() async throws {
        let body=Data("four".utf8)
        let digest=SHA256.hash(data:body).map{String(format:"%02x",$0)}.joined()
        let file=Assets.Asset(key:"k",name:"Image.dmg",size:4,sha256:digest)
        func collect(_ saved:Data=Data(),_ reply:@escaping @Sendable (Int,Data)->(Data,Problem?)) async throws ->(Data,[String],[Int]) {
            let calls=Calls()
            let result=try await Assets.collect(file,saved:saved,onBytes:{_ in},pause:.zero){request,resume,_ in
                await calls.add(request,resume)
                return reply(await calls.hosts.count,resume)
            }
            return (result,await calls.hosts,await calls.ranges)
        }
        var t=try await collect{_,_ in (body,nil)}
        precondition(t.0==body && t.1==["raw.githubusercontent.com"])
        // GitHub is blocked. jsDelivr continues from where it stopped.
        t=try await collect{n,_ in n==1 ? (Data("fo".utf8),.mirror):(body,nil)}
        precondition(t.0==body && t.1==["raw.githubusercontent.com","cdn.jsdelivr.net"] && t.2==[0,2])
        t=try await collect(Data("fou".utf8)){_,_ in (body,nil)}
        precondition(t.2==[3])
        // A replaced file is thrown away, never resumed or returned.
        t=try await collect{n,_ in n==1 ? (Data("evil".utf8),nil):(body,nil)}
        precondition(t.0==body && t.2==[0,0])
        do {
            _ = try await collect{_,resume in (resume+Data("f".utf8).prefix(resume.isEmpty ? 1:0),.mirror)}
            fatalError("Invented a file")
        } catch let partial as Assets.Partial {precondition(partial.body==Data("f".utf8))}
        do {_ = try await collect{_,_ in (Data("evil".utf8),nil)};fatalError("Accepted a replaced file")}
        catch let partial as Assets.Partial {precondition(partial.body.isEmpty)}
        print("Passed fallback order, resume, replaced files and bounded rounds.")
    }
    private static func verifyDirectory(_ path:URL,_ progress:Observations)throws {
        let fm=FileManager.default
        precondition(path.lastPathComponent==Assets.folder)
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
        let folder=parent.appendingPathComponent(Assets.folder), part=parent.appendingPathComponent(Assets.folder+".part")
        func saved()->Set<String> {Set((try? fm.contentsOfDirectory(atPath:folder.path)) ?? [])}
        do {
            _ = try await Assets.stage(in:parent,progress:{_ in}) { file,_,_ in
                Data(repeating:0,count:file.size)
            }
            fatalError("Accepted unpinned manifest")
        } catch Problem.integrity {}
        precondition(saved().isEmpty)
        do {
            _ = try await Assets.stage(in:parent,progress:{_ in}) { _,_,_ in throw CancellationError() }
            fatalError("Ignored cancellation")
        } catch is CancellationError {}
        precondition(saved().isEmpty)
        // A planted file is replaced, not trusted because of its name.
        try Data(repeating:7,count:Assets.manifest.size).write(to:folder.appendingPathComponent(Assets.manifest.name))
        let asked=Observations()
        do {
            _ = try await Assets.stage(in:parent,progress:{_ in}) { file,_,_ in asked.append(file.size);throw CancellationError() }
        } catch is CancellationError {}
        precondition(asked.all==[Assets.manifest.size] && saved().isEmpty)
        print("Passed untrusted manifest and cancellation cleanup checks.")
        guard let dir=ProcessInfo.processInfo.environment["FLIGHT_TEST_ASSETS"] else { return }
        let root=URL(fileURLWithPath:dir,isDirectory:true)
        for mode in ["cancel","corrupt","partial","success"] {
            let progress=Observations(),fetched=Observations(),resumed=Observations()
            do {
                let result=try await Assets.stage(in:parent,progress:{ progress.append($0) }) { file,saved,received in
                    var bytes=try Data(contentsOf:root.appendingPathComponent(file.name))
                    fetched.append(bytes.count)
                    if file.name=="Image.dmg" {
                        resumed.append(saved.count)
                        if mode=="cancel" { throw CancellationError() }
                        if mode=="partial" { throw Assets.Partial(body:bytes.prefix(1000)) }
                        if mode=="corrupt" {bytes[0] ^= 1}
                    }
                    received(bytes.count)
                    return bytes
                }
                precondition(mode=="success")
                try verifyDirectory(result, progress)
                // Only the image was still missing, and it continued.
                precondition(fetched.all.count==1 && resumed.all==[1000] && !fm.fileExists(atPath:part.path))
            } catch Problem.integrity { precondition(mode=="corrupt") }
              catch Problem.mirror { precondition(mode=="partial" && fm.fileExists(atPath:part.path)) }
              catch is CancellationError { precondition(mode=="cancel") }
            // Finished files are kept. The image appears only once it is whole.
            precondition(saved().count==(mode=="success" ? 5:4) && saved().contains("Image.dmg")==(mode=="success"))
        }
        print("Passed Xcode 27C47 payloads, one-bit image corruption, kept files and a resumed image.")
    }
}
