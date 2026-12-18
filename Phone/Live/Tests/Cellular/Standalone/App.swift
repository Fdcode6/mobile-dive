import SwiftUI
import Network

@main struct DiveCheck: App {
    var body: some Scene { WindowGroup { CheckPage().preferredColorScheme(.dark) } }
}
struct CheckPage: View {
    @State private var probe: LocalHello?
    @State private var rows = [String]()
    @State private var browser: NWBrowser?
    @State private var phaseID = UUID()
    @Environment(\.scenePhase) private var phase
    var body: some View {
        NavigationStack {
            List {
                Section("Connection checks") {
                    Button("1   Check Wi-Fi") { run("Wi-Fi", nearby: false) }
                    Button("2   Check 5G") { run("5G", nearby: false) }
                    Button("3   Try nearby discovery") { run("Nearby", nearby: true) }
                }.disabled(probe != nil)
                if probe != nil { ProgressView("Checking…") }
                Section {
                    ForEach(Array(rows.enumerated()), id: \.offset) { row in
                        Text(row.element).font(.body).textSelection(.enabled)
                    }
                } header: { Text("Results") } footer: {
                    Text("The labels describe the test you chose. This checks the first Apple reply on this phone only. No pairing, screen capture or microphone access.")
                }
            }.navigationTitle("Dive Check")
        }.onChange(of: phase) { _, new in if new == .background { stop() } }
    }
    func stop() {
        phaseID = UUID()
        probe?.cancel()
        probe = nil
        browser?.cancel()
        browser = nil
    }
    func run(_ label: String, nearby: Bool) {
        stop()
        if nearby {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let b = NWBrowser(for: .bonjour(type: "_mobiledive._tcp", domain: "local."),using: params)
            browser = b
            b.start(queue: .main)
        }
        let id = phaseID
        let a = LocalHello(.v4)
        probe = a
        DispatchQueue.main.asyncAfter(deadline: .now() + (nearby ? 5 : 0)) {
            guard id == phaseID else {return}
            a.start { first in
                guard id == phaseID else {return}
                let b = LocalHello(.v6)
                probe = b
                b.start { last in
                    guard id == phaseID else {return}
                    let row = "\(label)\nIPv4 · \(first.rawValue)\nIPv6 · \(last.rawValue)"
                    rows.insert(row, at: 0)
                    try? rows.joined(separator: "\n").write(to: URL.documentsDirectory.appendingPathComponent("checks.txt"), atomically:true, encoding:.utf8)
                    stop()
                }
            }
        }
    }
}
