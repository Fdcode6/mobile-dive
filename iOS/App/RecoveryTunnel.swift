import Foundation
import NetworkExtension

/// Never enumerate or modify another provider's settings. No connect-on-demand.
@MainActor final class RecoveryTunnel {
    static let providerID="io.github.pallavag.skydive.live.route"
    private var session:NETunnelProviderSession?
    private static func existing() async throws -> NETunnelProviderManager? {
        try await NETunnelProviderManager.loadAllFromPreferences().first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerID
        }
    }
    func start() async throws {
        // A previous stop may have completed while iOS had us suspended.
        // Never replace a live session or disturb a different provider.
        if let prior=session {
            guard prior.status == .disconnected || prior.status == .invalid else {throw RecoveryError.busy}
            session=nil
        }
        let manager:NETunnelProviderManager
        do {
            if let current=try await Self.existing() {manager=current}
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
        } catch {throw RecoveryError.approval}
        try Task.checkCancellation()
        guard let connection=manager.connection as? NETunnelProviderSession else {throw RecoveryError.vpn}
        guard connection.status == .disconnected || connection.status == .invalid else {throw RecoveryError.vpnStop}
        session=connection
        do {try connection.startTunnel(options:["session":UUID().uuidString as NSString])}
        catch {throw RecoveryError.vpn}
        for round in 0..<80 {
            try Task.checkCancellation()
            if connection.status == .connected {
                try await Task.sleep(for:.milliseconds(350))
                guard connection.status == .connected else {throw RecoveryError.vpn}
                return
            }
            if round>8 && (connection.status == .disconnected || connection.status == .invalid) {break}
            try await Task.sleep(for:.milliseconds(150))
        }
        throw RecoveryError.vpn
    }
    func requestStop() { session?.stopVPNTunnel() }
    func close() async ->Bool {
        guard let connection=session else {return true}
        connection.stopVPNTunnel()
        for _ in 0..<45 {
            if connection.status == .disconnected || connection.status == .invalid {
                if session === connection {session=nil}
                return true
            }
            try? await Task.sleep(for:.milliseconds(110))
        }
        return false
    }
    func remove() async throws {
        guard let current=try await Self.existing() else {return}
        guard current.connection.status == .disconnected || current.connection.status == .invalid else {throw RecoveryError.vpnStop}
        try await current.removeFromPreferences()
    }
}

#if DIVE_FLIGHT
extension RecoveryTunnel {
    var connected:Bool { session?.status == .connected }
    /// An observation failure must never hold up cancelling or stopping the VPN.
    func progress() async -> Int {
        guard let current=session, current.status == .connected else { return -1 }
        return await withCheckedContinuation { completion in
            let reply=FlightRouteReply(completion)
            do {
                try current.sendProviderMessage(Data([0x44,1])) { packet in
                    Task { @MainActor in reply.finish(packet) }
                }
            } catch { reply.finish(nil); return }
            Task { @MainActor in
                try? await Task.sleep(for:.milliseconds(250))
                reply.finish(nil)
            }
        }
    }
}

@MainActor private final class FlightRouteReply {
    var completion:CheckedContinuation<Int,Never>?
    init(_ completion:CheckedContinuation<Int,Never>){self.completion=completion}
    func finish(_ packet:Data?) {
        guard let resume=completion else {return}
        completion=nil
        if let packet, packet.count==2, packet.first==1, let mask=packet.last {
            resume.resume(returning:Int(mask))
        } else { resume.resume(returning:-2) }
    }
}
#endif
