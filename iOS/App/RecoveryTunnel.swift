import Foundation
@preconcurrency import NetworkExtension

/// The route from this phone back to itself. Never enumerate or modify another
/// provider's settings. No connect-on-demand.
///
/// iOS runs one VPN at a time, so starting ours replaces the owner's. When a
/// VPN they already run returns 10.7.0.1 to this phone, use it as it is.
@MainActor final class RecoveryTunnel {
    static let providerID=(Bundle.main.bundleIdentifier ?? "io.github.pallavag.skydive.live")+".route"
    private var session:NETunnelProviderSession?
    private(set) var shared=false
    /// Another VPN was up when ours started, so iOS has disconnected it.
    private(set) var displaced=false
    private static func existing() async throws -> NETunnelProviderManager? {
        try await NETunnelProviderManager.loadAllFromPreferences().first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerID
        }
    }
    private static func idle(_ connection:NEVPNConnection)->Bool {
        connection.status == .disconnected || connection.status == .invalid
    }
    private static func settle(_ connection:NEVPNConnection,rounds:Int=45) async -> Bool {
        for _ in 0..<rounds {
            if idle(connection) {return true}
            try? await Task.sleep(for:.milliseconds(110))
        }
        return idle(connection)
    }
    func start(service:UInt16=FlightPort.usual) async throws {
        // A previous stop may have completed while iOS had us suspended.
        // Never replace a live session or disturb a different provider.
        if let prior=session {
            guard await Self.settle(prior) else {throw FlightFault.vpnStop}
            session=nil
        }
        shared=false
        let manager:NETunnelProviderManager
        do {
            let current=try await Self.existing()
            // Our own route left on by an interrupted run. It carries nothing
            // else, so close it here instead of sending the owner to Settings.
            if let old=current?.connection,!Self.idle(old) {
                old.stopVPNTunnel()
                guard await Self.settle(old) else {throw FlightFault.vpnStop}
            }
            try Task.checkCancellation()
            displaced=LoopbackProbe.hasVPN()
            if displaced,await LoopbackProbe.returns() {
                shared=true;displaced=false
                return
            }
            if let current {manager=current}
            else {
                manager=NETunnelProviderManager()
                let config=NETunnelProviderProtocol()
                config.providerBundleIdentifier=Self.providerID
                config.serverAddress="This iPhone"
                config.disconnectOnSleep=true
                manager.protocolConfiguration=config
                manager.localizedDescription="Mobile Dive Local"
            }
            if !manager.isEnabled || manager.isOnDemandEnabled {
                manager.isOnDemandEnabled=false
                manager.isEnabled=true
                try await manager.saveToPreferences()
                try await manager.loadFromPreferences()
            }
        } catch let fault as FlightFault {throw fault}
        catch is CancellationError {throw CancellationError()}
        catch {throw FlightFault.vpnPermission.traced(Self.describe(error))}
        try Task.checkCancellation()
        guard let connection=manager.connection as? NETunnelProviderSession else {throw FlightFault.vpnStart}
        session=connection
        do {try connection.startTunnel(options:["session":UUID().uuidString as NSString,"service":NSNumber(value:service)])}
        catch {throw FlightFault.vpnStart.traced(Self.describe(error))}
        for round in 0..<80 {
            try Task.checkCancellation()
            if connection.status == .connected {
                try await Task.sleep(for:.milliseconds(350))
                guard connection.status == .connected else {throw FlightFault.vpnLost}
                return
            }
            if round>8 && Self.idle(connection) {break}
            try await Task.sleep(for:.milliseconds(150))
        }
        throw FlightFault.vpnStart.traced(await Self.reason(connection))
    }
    /// Apple's error domain and number, never its text.
    nonisolated private static func describe(_ error:Error)->String {
        let e=error as NSError
        return "\(e.domain) \(e.code)"
    }
    private static func reason(_ connection:NEVPNConnection) async -> String {
        await withCheckedContinuation { reply in
            connection.fetchLastDisconnectError { error in
                reply.resume(returning:error.map(describe) ?? "status \(connection.status.rawValue)")
            }
        }
    }
    func requestStop() { session?.stopVPNTunnel() }
    func close() async ->Bool {
        guard let connection=session else {return true}
        connection.stopVPNTunnel()
        guard await Self.settle(connection) else {return false}
        if session === connection {session=nil}
        return true
    }
    func remove() async throws {
        guard let current=try await Self.existing() else {return}
        if !Self.idle(current.connection) {
            current.connection.stopVPNTunnel()
            guard await Self.settle(current.connection) else {throw FlightFault.vpnStop}
        }
        try await current.removeFromPreferences()
    }
}

#if DIVE_FLIGHT
extension RecoveryTunnel {
    var connected:Bool { shared || session?.status == .connected }
    /// An observation failure must never hold up cancelling or stopping the VPN.
    /// Every answer also renews the route, which ends by itself without its app.
    func progress() async -> Int {
        guard !shared else { return -4 }
        guard connected else { return -1 }
        guard let packet=await send([0x44,1]), packet.count==2, packet.first==1, let mask=packet.last else { return -2 }
        return Int(mask)
    }
    /// Point our own route at the port the pairing service is using.
    func follow(_ port:UInt16) async {
        guard !shared else { return }
        _=await send([0x44,2,UInt8(port>>8),UInt8(truncatingIfNeeded:port)])
    }
    /// Let the port search greet this phone's other high ports. The extension
    /// also ends this by itself after 45 seconds.
    func search(_ on:Bool) async {
        guard !shared else { return }
        _=await send([0x44,3,on ? 1:0])
    }
    private func send(_ bytes:[UInt8]) async -> Data? {
        guard let current=session, current.status == .connected else { return nil }
        return await withCheckedContinuation { completion in
            let reply=FlightRouteReply(completion)
            do {
                try current.sendProviderMessage(Data(bytes)) { packet in
                    Task { @MainActor in reply.finish(packet) }
                }
            } catch { reply.finish(nil); return }
            Task { @MainActor in
                try? await Task.sleep(for:.milliseconds(400))
                reply.finish(nil)
            }
        }
    }
}

@MainActor private final class FlightRouteReply {
    var completion:CheckedContinuation<Data?,Never>?
    init(_ completion:CheckedContinuation<Data?,Never>){self.completion=completion}
    func finish(_ packet:Data?) {
        guard let resume=completion else {return}
        completion=nil
        resume.resume(returning:packet)
    }
}
#endif
