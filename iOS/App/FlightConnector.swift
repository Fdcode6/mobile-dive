import Foundation

/// Finds this phone's pairing service and opens one verified link to it.
///
/// The service's port is not fixed, other listeners can hold the usual one, and
/// iOS refuses new links on cellular alone. Each case has its own way out, tried
/// here in order before the owner is asked for anything. No input is ever sent
/// while connecting, so every retry is safe.
@MainActor final class FlightConnector {
    struct Host {
        /// Throws once this attempt was cancelled or replaced.
        let check:()throws->Void
        let waitActive:(Double)async throws->Void
        let say:(String)->Void
        /// Ask the owner to leave cellular for a moment. Nil when not possible.
        var leaveCellular:(()async throws->Void)?=nil
        var renewed:(RecoveryTunnel,FlightDriver)->Void={_,_ in}
        var look:()async->FlightPort.Hints={await FlightPort.look()}
    }
    private(set) var route:RecoveryTunnel
    private(set) var driver:FlightDriver
    private let path:FlightPath
    private let host:Host
    private let looking:Task<FlightPort.Hints,Never>
    private(set) var finding=FlightFinding()
    private var hints=FlightPort.Hints()
    /// Ports where something that isn't the pairing service answered.
    private var occupied=Set<UInt16>()

    /// The lookup runs while the route starts, so it rarely adds any time.
    init(route:RecoveryTunnel,driver:FlightDriver,path:FlightPath,host:Host) {
        self.route=route;self.driver=driver;self.path=path;self.host=host
        looking=Task {await host.look()}
    }

    /// A new link for the same attempt, after services were installed.
    func successor()->FlightConnector {
        FlightConnector(route:RecoveryTunnel(),driver:FlightDriver(),path:path,host:host)
    }

    func open(_ pairing:Data) async throws {
        hints=await looking.value
        try host.check()
        finding.localNetworkDenied=hints.denied
        finding.developerMode=DeveloperMode.enabled()
        path.fact("Route",route.shared ? "your VPN":"Mobile Dive Local")
        if route.displaced {path.fact("Other VPN","was connected")}
        path.fact("Developer Mode",finding.developerMode.map{$0 ? "on":"off"} ?? "not reported")
        path.fact("Pairing service",hints.denied ? "Local Network is off" :
            hints.adverts.contains(where:\.local) ? "advertised":"not advertised")
        guard finding.developerMode != false else {throw fault()}

        var attempt=try await doors(pairing)
        if attempt.opening.wrongDoor,path.kind == .cellular {
            guard let leave=host.leaveCellular else {finding.cellularOnly=true;throw fault()}
            try await leave()
            attempt=try await again(pairing,after:850)
            if attempt.opening.wrongDoor {attempt=try await again(pairing,after:1000)}
        } else if attempt.opening.wrongDoor {
            host.say("Looking for iPhone controls…")
            attempt=try await again(pairing,after:850)
        }
        if attempt.opening.wrongDoor {
            guard path.kind != .cellular else {finding.cellularOnly=true;throw fault()}
            attempt=try await search(pairing) ?? attempt
        }
        for delay in [1200,3000] where attempt.opening.stalled {
            // The phone was recognized, then went quiet. A new route clears a
            // stuck tunnel listener without touching the saved pairing.
            host.say("Reconnecting to iPhone controls…")
            try await renew(attempt.port,after:delay)
            attempt=try await knock(attempt.port,pairing)
        }
        guard attempt.opening == .ready else {throw fault()}
        FlightPort.remember(attempt.port)
        path.fact("Port",attempt.port==FlightPort.usual ? "usual":"moved")
    }

    private func fault()->FlightFault {
        .opening(finding).traced(finding.last.line+(finding.searched ? " · searched":""))
    }
    private func alive() throws {
        try host.check()
        guard route.connected else {path.mark("route-down");throw FlightFault.vpnLost}
    }
    private func knock(_ port:UInt16,_ pairing:Data) async throws -> FlightAttempt {
        try alive()
        await route.follow(port)
        path.mark("opening")
        let result=await driver.open(pairing,port:port)
        try host.check()
        let mask=await route.progress()
        try host.check()
        path.mark(result.opening.rawValue,mask,note:result.line)
        if result.opening == .silent {occupied.insert(port)}
        // Keep the try that says the most. Silence means something answered.
        if !(finding.last.opening == .silent && [.refused,.timeout,.unreachable].contains(result.opening)) {finding.last=result}
        return result
    }
    private func doors(_ pairing:Data) async throws -> FlightAttempt {
        var last=finding.last
        for port in FlightPort.order(hints,remembered:FlightPort.remembered()) where !occupied.contains(port) {
            last=try await knock(port,pairing)
            if !last.opening.wrongDoor {return last}
        }
        return last
    }
    private func again(_ pairing:Data,after delay:Int) async throws -> FlightAttempt {
        try await Task.sleep(for:.milliseconds(delay))
        try await host.waitActive(6)
        return try await doors(pairing)
    }
    private func search(_ pairing:Data) async throws -> FlightAttempt? {
        try alive()
        host.say("Finding where iOS moved its controls…")
        path.mark("search")
        await route.search(true)
        // Greet the silent ports once more too. The service itself can be slow
        // for a moment, and skipping it would hide the only right answer.
        let result=await driver.sweep(skipping:[])
        await route.search(false)
        finding.searched=true
        try host.check()
        path.mark(result.port == nil ? "search-empty":"search-found",note:"\(result.tried) ports \(result.milliseconds) ms")
        finding.answeredForAll=result.answeredForAll
        try alive()
        guard let port=result.port else {return nil}
        return try await knock(port,pairing)
    }
    private func renew(_ port:UInt16,after delay:Int) async throws {
        path.mark("renew-route")
        await driver.close()
        guard await route.close() else {throw FlightFault.vpnStop}
        try host.check()
        try await Task.sleep(for:.milliseconds(delay))
        try await host.waitActive(6)
        let next=RecoveryTunnel()
        route=next;driver=FlightDriver()
        host.renewed(next,driver)
        try await next.start(service:port)
        try host.check()
        try await host.waitActive(6)
    }
}
