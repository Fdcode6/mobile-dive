import Foundation
import CryptoKit
import Network

/// The signed app contains only the expected names, lengths and digests.
/// No pairing material or device information goes to the community mirror.
enum FlightAssets {
    enum Problem: Error, Equatable {
        case wifi, storage, mirror, integrity, request, apple, denied, malformed, oversized
    }

    struct Asset: Sendable {
        let key: String
        let name: String
        let size: Int
        let sha256: String
    }

    // From Xcode 27.3, build 27C47. The mirror's BuildManifest.plist changes
    // four Info.Path entries to flat names. The four payloads match Xcode.
    static let manifest = Asset(key: "", name: "BuildManifest.plist", size: 804_097,
        sha256: "82dfaea6380c3c4e4c9f2d367b0f8524d3ccf3669ad5ce7d4a4f84b9daed61cb")
    static let payloads = [
        Asset(key: "Cryptex1,CryptexInfoPlist", name: "Image.dmg.cryptex_info", size: 428,
              sha256: "d4cc2a0ac05e7df055e508a121188f046e0c811fb51df3196b47fa6d27631dfc"),
        Asset(key: "Cryptex1,GenericTrustCache", name: "Image.dmg.trustcache", size: 1_983,
              sha256: "d679b8aba65c3b38a0effb50c6e64865bcf83501bf614e212bd1343731b540ba"),
        Asset(key: "Cryptex1,GenericVolume", name: "Image.dmg.root_hash", size: 229,
              sha256: "757685da3dbc0d572682359ae9fb6ddcc53bf46f9af178359d55a03c6d40f500"),
        Asset(key: "Cryptex1,GenericDmg", name: "Image.dmg", size: 19_717_632,
              sha256: "e4b0de4bdf85edaacd01da60813e19aace08c727acb4ceb0e5309c7a3d2d8cea")
    ]
    // The same commit from GitHub and from jsDelivr's public copy of it. Some
    // networks block one. A source is never trusted: every file has to match
    // the size and digest above, whoever sent it.
    static let sources = [
        URL(string: "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/03e4af735b4aed4139404f1ca3ad708033abca5a/PersonalizedImages/Xcode_iOS_DDI_Cryptex/")!,
        URL(string: "https://cdn.jsdelivr.net/gh/doronz88/DeveloperDiskImage@03e4af735b4aed4139404f1ca3ad708033abca5a/PersonalizedImages/Xcode_iOS_DDI_Cryptex/")!,
        URL(string: "https://fastly.jsdelivr.net/gh/doronz88/DeveloperDiskImage@03e4af735b4aed4139404f1ca3ad708033abca5a/PersonalizedImages/Xcode_iOS_DDI_Cryptex/")!
    ]
    static let folder = "support-27C47"
    static let controller = URL(string: "https://gs.apple.com/TSS/controller?action=2")!
    static let ticketLimit = 512 * 1024

    /// Which source sent the last file, for the report.
    private final class Note: @unchecked Sendable {
        private let lock = NSLock()
        private var value = "saved copy"
        var text: String { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
    }
    private static let note = Note()
    static var source: String { note.text }

    private static var store: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }
    /// Once iOS has the image these files have no further use.
    static func discard() {
        try? FileManager.default.removeItem(at: store.appendingPathComponent(folder, isDirectory: true))
    }

    static func prepare(progress: @escaping @Sendable (Int) -> Void) async throws -> URL {
        note.text = "saved copy"
        return try await stage(in: store, progress: progress) { file, saved, onBytes in
            try await requireWiFi()
            return try await collect(file, saved: saved, onBytes: onBytes) { request, resume, onBytes in
                let transfer = Transfer(limit: file.size, failure: .mirror, resume: resume, onBytes: onBytes)
                do { return (try await transfer.fetch(request, using: configuration()), nil) }
                catch let problem as Problem { return (transfer.received, problem) }
            }
        }
    }

    /// Bytes so far, and the problem if they aren't complete.
    typealias Fetch = @Sendable (URLRequest, Data, @escaping @Sendable (Int) -> Void) async throws -> (Data, Problem?)

    /// Go around the sources, continuing where the last one stopped. Two full
    /// rounds without a complete file means this network can't provide it.
    static func collect(_ file: Asset, saved: Data, onBytes: @escaping @Sendable (Int) -> Void,
                        pause: Duration = .milliseconds(400), fetch: Fetch) async throws -> Data {
        var body = saved.count < file.size ? saved : Data()
        for turn in 0..<(sources.count * 2) {
            try Task.checkCancellation()
            let source = sources[turn % sources.count]
            note.text = source.host() ?? "unknown"
            let (bytes, problem) = try await fetch(assetRequest(file, from: source, after: body.count), body, onBytes)
            if problem == nil {
                if matches(bytes, file) { return bytes }
                body = Data()  // Someone replaced the file. Start over elsewhere.
            } else if problem == .oversized {
                body = Data()
            } else {
                body = bytes.count < file.size ? bytes : Data()
            }
            try await Task.sleep(for: pause)
        }
        throw Partial(body: body)
    }
    struct Partial: Error { let body: Data }

    private static func matches(_ body: Data, _ file: Asset) -> Bool {
        body.count == file.size && SHA256.hash(data: body).map({ String(format: "%02x", $0) }).joined() == file.sha256
    }

    typealias Download = @Sendable (Asset, Data, @escaping @Sendable (Int) -> Void) async throws -> Data

    /// Finished files stay for the next attempt and are checked again before
    /// use. An unfinished one is kept apart so it can never be mistaken for one.
    static func stage(in parent: URL, progress: @escaping @Sendable (Int) -> Void,
                      download: Download) async throws -> URL {
        try Task.checkCancellation()
        let files = [manifest] + payloads
        let total = files.reduce(0) { $0 + $1.size }
        let directory = parent.appendingPathComponent(folder, isDirectory: true)
        let part = parent.appendingPathComponent(folder + ".part")
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        } catch { throw Problem.storage }
        var digests = [String:Data]()
        var downloaded = 0
        progress(0)
        for file in files {
            try Task.checkCancellation()
            let offset = downloaded
            // Only compiled-in names can reach the file system.
            let target = directory.appendingPathComponent(file.name)
            var body = (try? Data(contentsOf: target)) ?? Data()
            let kept = matches(body, file)
            if !kept {
                try? fm.removeItem(at: target)
                let saved = file.name == "Image.dmg" ? ((try? Data(contentsOf: part)) ?? Data()) : Data()
                do {
                    body = try await download(file, saved) { bytes in
                        progress(min(99, (offset + bytes) * 100 / total))
                    }
                } catch let partial as Partial {
                    if file.name == "Image.dmg", !partial.body.isEmpty { try? write(partial.body, to: part) }
                    throw Problem.mirror
                }
                try Task.checkCancellation()
            }
            guard matches(body, file) else { throw Problem.integrity }
            if file.key.isEmpty {
                digests = try manifestDigests(body)
            } else {
                guard Data(SHA384.hash(data: body)) == digests[file.key] else { throw Problem.integrity }
            }
            if !kept { do { try write(body, to: target) } catch { throw Problem.storage } }
            downloaded += body.count
        }
        try? fm.removeItem(at: part)
        try Task.checkCancellation()
        progress(100)
        return directory
    }
    private static func write(_ body: Data, to target: URL) throws {
        #if os(iOS)
        try body.write(to: target, options: [.atomic, .completeFileProtection])
        #else
        try body.write(to: target, options: [.atomic])
        #endif
    }

    static func manifestDigests(_ body: Data) throws -> [String: Data] {
        guard let plist = dictionary(body), plist["ProductBuildVersion"] as? String == "27C47",
              let identities = plist["BuildIdentities"] as? [[String:Any]] else { throw Problem.integrity }
        let selected = identities.filter {
            let info = $0["Info"] as? [String:Any]
            return (info?["Variant"] as? String)?.hasSuffix("Developer Disk Image Cryptex") == true
        }
        guard selected.count == 1,
              let parts = selected[0]["Manifest"] as? [String:[String:Any]] else { throw Problem.integrity }
        var result = [String:Data]()
        for file in payloads {
            guard let part = parts[file.key], let info = part["Info"] as? [String:Any],
                  info["Path"] as? String == file.name,
                  let digest = part["Digest"] as? Data, digest.count == 48 else { throw Problem.integrity }
            result[file.key] = digest
        }
        return result
    }

    static func ticket(for request: Data) async throws -> Data {
        try Task.checkCancellation()
        let post = try ticketRequest(request)
        try await requireWiFi()
        let result = try await Transfer(limit: ticketLimit, failure: .apple)
            .fetch(post, using: configuration())
        try Task.checkCancellation()
        return try parseTicket(result)
    }

    static func assetRequest(_ file: Asset, from source: URL = sources[0], after count: Int = 0) -> URLRequest {
        var request = URLRequest(url: source.appendingPathComponent(file.name))
        if count > 0 { request.setValue("bytes=\(count)-", forHTTPHeaderField: "Range") }
        request.setValue("MobileDive/1", forHTTPHeaderField: "User-Agent")
        request.allowsCellularAccess = false
        return request
    }

    static func ticketRequest(_ body: Data) throws -> URLRequest {
        guard body.count <= ticketLimit, let d = dictionary(body),
              d["@Cryptex1,Ticket"] as? Bool == true,
              let nonce = d["Cryptex1,Nonce"] as? Data, !nonce.isEmpty,
              let id = d["Cryptex1,UDID"] as? Data, !id.isEmpty else { throw Problem.request }
        var req = URLRequest(url: controller)
        req.allowsCellularAccess = false
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("InetURL/1.0", forHTTPHeaderField: "User-Agent")
        return req
    }

    static func parseTicket(_ data: Data) throws -> Data {
        guard data.count <= ticketLimit else { throw Problem.oversized }
        let success = Data("STATUS=0&MESSAGE=SUCCESS&REQUEST_STRING=".utf8)
        guard data.starts(with: success) else {
            if data.starts(with: Data("STATUS=".utf8)), !data.starts(with: Data("STATUS=0&".utf8)) {
                throw Problem.denied
            }
            throw Problem.malformed
        }
        let payload = data.dropFirst(success.count)
        guard let text = String(data: payload, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              text.hasSuffix("</plist>"), !text.contains("&REQUEST_STRING="),
              let plist = dictionary(Data(text.utf8)),
              let ticket = (plist["Cryptex1,Ticket"] ?? plist["ApImg4Ticket"]) as? Data,
              (64...256*1024).contains(ticket.count) else { throw Problem.malformed }
        // iOS is the authority for the signature and the target device.
        return ticket
    }

    private static func dictionary(_ data: Data) -> [String:Any]? {
        try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String:Any]
    }

    private static func requireWiFi() async throws {
        try Task.checkCancellation()
        // A VPN hides Wi-Fi from the default path, so ask about Wi-Fi itself.
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        defer { monitor.cancel() }
        let status = AsyncStream<Bool> { continuation in
            monitor.pathUpdateHandler = { path in
                continuation.yield(path.status == .satisfied)
                continuation.finish()
            }
            monitor.start(queue: DispatchQueue.global(qos: .utility))
        }
        for await available in status {
            try Task.checkCancellation()
            guard available else { throw Problem.wifi }
            return
        }
        throw CancellationError()
    }

    static func configuration() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCredentialStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.allowsCellularAccess = false
        c.waitsForConnectivity = false
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 600
        return c
    }

    /// One data task per request. Foundation serializes callbacks on its
    /// private delegate queue. Cancellation can arrive on any thread.
    final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let limit: Int
        private let failure: Problem
        private let onBytes: @Sendable (Int) -> Void
        private var body: Data
        private let resumed: Int
        private var fault: Problem?
        private var accepted = false
        private var reply: CheckedContinuation<Data, Error>?
        private var lastPercent = -1
        private let lock = NSLock()
        private var active: URLSessionDataTask?
        private var cancelled = false

        /// What arrived before a failure. Read it only after fetch has thrown.
        var received: Data { body }

        init(limit: Int, failure: Problem, resume: Data = Data(), onBytes: @escaping @Sendable (Int) -> Void = { _ in }) {
            self.limit = limit
            body = resume
            resumed = resume.count
            self.failure = failure
            self.onBytes = onBytes
        }

        func fetch(_ request: URLRequest, using config: URLSessionConfiguration) async throws -> Data {
            try Task.checkCancellation()
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let task = session.dataTask(with: request)
                    reply = continuation
                    lock.withLock {
                        active = task
                        if cancelled { task.cancel() } else { task.resume() }
                    }
                }
            } onCancel: {
                self.lock.withLock {
                    self.cancelled = true
                    self.active?.cancel()
                }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                              ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                        didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse, [200, 206].contains(http.statusCode),
                  http.url == dataTask.originalRequest?.url, http.url?.scheme == "https" else {
                fault = failure
                completionHandler(.cancel)
                return
            }
            if http.statusCode == 206 {
                guard resumed > 0, http.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(resumed)-") == true else {
                    fault = failure
                    completionHandler(.cancel)
                    return
                }
            } else {
                body.removeAll()  // The whole file again, from the beginning.
            }
            guard http.expectedContentLength <= Int64(limit - body.count) else {
                fault = .oversized
                completionHandler(.cancel)
                return
            }
            accepted = true
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard fault == nil, accepted else { return }
            guard data.count <= limit - body.count else {
                fault = .oversized
                dataTask.cancel()
                return
            }
            body.append(data)
            let percent = body.count * 100 / limit
            if percent > lastPercent {
                lastPercent = percent
                onBytes(body.count)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let wasCancelled = lock.withLock {
                active = nil
                return cancelled
            }
            guard let reply else { return }
            self.reply = nil
            if wasCancelled { reply.resume(throwing: CancellationError()) }
            else if let fault { reply.resume(throwing: fault) }
            else if error != nil || !accepted { reply.resume(throwing: failure) }
            else { reply.resume(returning: body) }
        }
    }
}
