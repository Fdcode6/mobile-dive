import SwiftUI
import Network

struct CellularPanel: View {
    @Environment(\.scenePhase) private var phase
    @State private var current: LocalHello?
    @State private var results: [LocalHello.Family: LocalHello.Result] = [:]
    @State private var browser: NWBrowser?
    @State private var runID = UUID()

    var body: some View {
        List {
            Section {
                ForEach(LocalHello.Family.allCases, id: \.self) { family in
                    LabeledContent(family.rawValue, value: results[family]?.rawValue ?? "—")
                }
            } header: { Text("On this iPhone") } footer: {
                Text("A reply only confirms the first handshake. This test never pairs, controls the phone or records the reply.")
            }
            Section {
                Button("Check local connection") { run(nearby: false) }
                Button("Check during nearby discovery") { run(nearby: true) }
            } footer: {
                Text("For the second test, turn Wi-Fi on without joining a network. This briefly looks for Mobile Dive on nearby devices.")
            }.disabled(current != nil)
            if current != nil { ProgressView("Checking…") }
        }
        .navigationTitle("Control diagnostics")
        .onDisappear { stop() }
        .onChange(of: phase) { _, new in if new != .active { stop() } }
    }

    private func run(nearby: Bool) {
        stop()
        results.removeAll()
        if nearby {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let discovery = NWBrowser(for: .bonjour(type: LiveConfig.serviceType, domain: "local."), using: params)
            browser = discovery
            discovery.start(queue: .main)
        }
        let id = runID
        let test = LocalHello(.v4)
        current = test
        DispatchQueue.main.asyncAfter(deadline: .now() + (nearby ? 2.5 : 0)) {
            guard id == runID else { return }
            test.start { first in
                guard id == runID else { return }
                results[.v4] = first
                let second = LocalHello(.v6)
                current = second
                second.start { last in
                    guard id == runID else { return }
                    results[.v6] = last
                    stop()
                }
            }
        }
    }

    private func stop() {
        runID = UUID()
        current?.cancel()
        current = nil
        browser?.cancel()
        browser = nil
    }
}
