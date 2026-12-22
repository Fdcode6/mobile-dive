#if DEBUG
import SwiftUI
import Darwin

/// Development builds only. Exercises the real connection on an already paired
/// phone and writes numbers to Documents/selfcheck.json. It shares no screen or
/// sound, contacts no server, and its only input is the tap on its own target.
///
///     xcrun devicectl device process launch --device <id> <bundle id> -- -selfcheck link
enum SelfCheck: String {
    case link, tap, check, pair, speed
    static var requested: Self? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-selfcheck"), args.indices.contains(index + 1) else { return nil }
        return Self(rawValue: args[index + 1])
    }
}

struct SelfCheckView: View {
    let kind: SelfCheck
    @ObservedObject var model: FlightModel
    @ObservedObject var live: FlightLive
    @State private var lines = [String]()
    var body: some View {
        NavigationStack {
            if kind == .tap { FlightView(model: model) }
            else if kind == .speed { SpeedCheckView(done: save).ignoresSafeArea() }
            else if kind != .link { LiveView(model: live, setup: model) }
            else {
                List(lines, id: \.self) { Text($0).font(.footnote.monospaced()) }.navigationTitle("Self check")
            }
        }
        // A locked or covered phone pauses the check instead of failing it.
        .task {
            try? FileManager.default.removeItem(at: URL.documentsDirectory.appending(path: "selfcheck.json"))
            try? await Task.sleep(for: .seconds(1.2))
            if kind == .speed { return }
            if kind == .tap {
                model.test()
                while model.busy { try? await Task.sleep(for: .milliseconds(100)) }
                save(["done": true, "title": model.title, "info": model.info, "hit": model.hit, "fault": model.fault?.label ?? "none", "report": model.report])
            } else if kind == .check {
                live.checkConnection()
                let start = ContinuousClock.now
                while live.phase != .idle { try? await Task.sleep(for: .milliseconds(100)) }
                save(["done": true, "checked": live.checked, "seconds": "\(ContinuousClock.now - start)",
                      "fault": live.fault?.label ?? "none", "report": live.report.split(separator: "\n").map(String.init)])
            } else if kind == .pair {
                // Only the wait is checked. Nothing changes unless the owner
                // approves a new pairing in Settings.
                let start = ContinuousClock.now
                model.pair()
                while model.pairing {
                    save(["done": false, "title": model.title, "seconds": Int((ContinuousClock.now - start).components.seconds)])
                    try? await Task.sleep(for: .seconds(1))
                }
                save(["done": true, "title": model.title, "fault": model.fault?.label ?? "none",
                      "seconds": Int((ContinuousClock.now - start).components.seconds)])
            } else {
                await SelfCheckRun { lines.append($0) }.all()
            }
        }
    }
}

private func save(_ value: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) else { return }
    try? data.write(to: URL.documentsDirectory.appending(path: "selfcheck.json"), options: [.atomic])
}

@MainActor private final class SelfCheckRun {
    private let say: (String) -> Void
    private var results = [String: Any]()
    init(_ say: @escaping (String) -> Void) { self.say = say }
    private func note(_ key: String, _ value: Any) {
        results[key] = value
        say("\(key): \(value)")
        save(results)
    }
    private func ms(_ start: ContinuousClock.Instant) -> Int {
        let d = ContinuousClock.now - start
        return Int(d.components.seconds * 1000) + Int(d.components.attoseconds / 1_000_000_000_000_000)
    }

    func all() async {
        note("done", false)
        note("device", FlightReport.device)
        note("developerMode", DeveloperMode.enabled().map { $0 ? "on" : "off" } ?? "not reported")
        note("otherVPN", LoopbackProbe.hasVPN())
        note("remembered", Int(FlightPort.remembered() ?? 0))
        var start = ContinuousClock.now
        let hints = await FlightPort.look()
        note("bonjour", hints.adverts.map { "\($0.port)\($0.local ? " this phone" : "")" }.sorted())
        note("bonjourMS", ms(start))
        note("localNetworkDenied", hints.denied)
        guard let pairing = try? PairStore.read() else { note("error", "not paired"); note("done", true); return }

        // 1. The usual path.
        await attempt("usual", pairing, look: { hints }) { link in
            self.note("usualSupport", "\(await link.driver.support())")
            let front = await link.driver.current(budget: 3800)
            self.note("usualFront", front.map { $0.valid ? ($0.pid == ProcessInfo.processInfo.processIdentifier ? "this app" : "other app") : ($0.reason ?? "invalid") } ?? "none")
            // 2. Replacing the driver on the same route while the first is open.
            let next = FlightDriver()
            let begun = ContinuousClock.now
            let second = await next.open(pairing, port: FlightPort.remembered() ?? FlightPort.usual)
            self.note("replacement", "\(second.line) in \(self.ms(begun)) ms")
            let again = await next.current(budget: 3800)
            self.note("replacementFront", again?.valid == true)
            await next.close()
        }

        // 3. Something else holds the advertised port and never answers.
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        defer { if listener >= 0 { close(listener) } }
        if let silent = Self.listen(listener) {
            await attempt("silentPort", pairing, look: { FlightPort.Hints(adverts: [.init(port: silent, local: true)]) }) { _ in }
        }

        // 4. The whole search, with and without the real service to find.
        let tunnel = RecoveryTunnel(), driver = FlightDriver()
        do {
            try await tunnel.start()
            await tunnel.search(true)
            let found = await driver.sweep(skipping: [])
            note("searchFound", "\(found.port ?? 0) after \(found.tried) ports in \(found.milliseconds) ms")
            let port = found.port ?? FlightPort.usual
            let empty = await driver.sweep(skipping: [port])
            note("searchWhole", "\(empty.port ?? 0) after \(empty.tried) ports in \(empty.milliseconds) ms, other listeners \(empty.answeredForAll ? "all" : "few")")
            // 5. Cancelling during a silent wait.
            start = .now
            await tunnel.search(true)
            if let silent = Self.port(listener) {
                async let blocked = driver.open(pairing, port: silent)
                try await Task.sleep(for: .milliseconds(300))
                driver.stop()
                note("cancel", "\(await blocked.line) in \(ms(start)) ms")
            }
        } catch { note("searchError", (error as? FlightFault)?.label ?? "\(error)") }
        await driver.close()
        note("routeClosed", await tunnel.close())
        note("done", true)
    }

    private func attempt(_ name: String, _ pairing: Data, look: @escaping () async -> FlightPort.Hints,
                         then work: (FlightConnector) async -> Void) async {
        let path = FlightPath(), tunnel = RecoveryTunnel()
        let link = FlightConnector(route: tunnel, driver: FlightDriver(), path: path,
            host: .init(check: {}, waitActive: { _ in }, say: { _ in }, look: look))
        let start = ContinuousClock.now
        do {
            try await tunnel.start()
            note(name + "RouteMS", ms(start))
            let opening = ContinuousClock.now
            try await link.open(pairing)
            note(name + "OpenMS", ms(opening))
            await work(link)
            note(name, "connected")
        } catch { note(name, (error as? FlightFault)?.label ?? "\(error)") }
        await link.driver.close()
        note(name + "Closed", await link.route.close())
        note(name + "Report", path.report(nil).split(separator: "\n").map(String.init))
        path.close()
    }

    private static func listen(_ fd: Int32) -> UInt16? {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return bound == 0 && Darwin.listen(fd, 8) == 0 ? port(fd) : nil
    }
    private static func port(_ fd: Int32) -> UInt16? {
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let code = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) }
        }
        let port = UInt16(bigEndian: address.sin_port)
        return code == 0 && FlightPort.valid(port) ? port : nil
    }
}
#endif
