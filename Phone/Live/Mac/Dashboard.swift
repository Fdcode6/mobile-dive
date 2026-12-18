import AppKit
import CoreImage.CIFilterBuiltins
import CryptoKit
import SwiftUI

enum LivePairing {
  static func code(_ config: LiveConfig) -> NSImage? {
    guard let json = try? JSONEncoder().encode(config) else { return nil }
    let data = json.base64EncodedString().replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    return qrImage("skydive-live://pair?v=1#" + data)
  }
  static func qrImage(_ message: String) -> NSImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(message.utf8)
    filter.correctionLevel = "M"
    guard let image = filter.outputImage?.transformed(by: .init(scaleX: 6, y: 6)),
      let cg = CIContext().createCGImage(image, from: image.extent)
    else { return nil }
    return NSImage(cgImage: cg, size: image.extent.size)
  }
  // Development builds may pair the specific device selected at build time.
  // The release app exposes only the local QR code with an explicit user action.
  static func install(_ config: LiveConfig, target: String) throws {
    let digest = SHA256.hash(data: Data(target.utf8)).map { String(format: "%02x", $0) }.joined()
    guard UUID(uuidString: target) != nil,
      Bundle.main.object(forInfoDictionaryKey: "LiveDevelopmentTarget") as? String == digest
    else { throw Failure("Use QR pairing.") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("live.json")
    try JSONEncoder().encode(config).write(to: file, options: .withoutOverwriting)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    p.arguments = [
      "devicectl", "device", "copy", "to", "--device", target, "--domain-type", "appDataContainer",
      "--domain-identifier", "io.github.pallavag.skydive.live", "--source", file.path,
      "--destination", "Documents/live.json", "--timeout", "15",
    ]
    p.standardError = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw Failure("Pairing transfer failed.") }
  }
}
final class LiveDashboard: ObservableObject {
  weak var owner: Companion?
  @Published var route = "Waiting for Wi-Fi"
  @Published var travel = false
  @Published var travelReady = false
  @Published var travelBusy = false
  @Published var travelNote = ""
  @Published var step: SetupStep = .network
  @Published var wifi = false
  @Published var remote = false
  @Published var online = false
  @Published var connected = false
  @Published var ax = false
  @Published var sky = false
  @Published var paused = false
  @Published var mic = ""
  @Published var note = ""
  @Published var qr: NSImage?
  @Published var showingGuide = false
  @Published var installing = false
  var ready: Bool { online && connected && ax && !mic.isEmpty && sky && !paused }
  func pair() {
    guard let owner, owner.call == nil else { return }
    showingGuide = false
    owner.qrUntil = now() + 60
    qr = LivePairing.code(owner.service.config.liveConfig)
  }
  func grant() {
    try? Setup.permissions(prompt: true)
    if let settings = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    {
      NSWorkspace.shared.open(settings)
    }
  }
  func launch() {
    do {
      let (app, cold) = try Setup.resolve(Options(["--setup"]))
      if cold { try Session(app).settleAfterLaunch() }
      if paused { app.activate(options: []) }
    } catch { owner?.lastReason = "Open Skydive from the ChatGPT sidebar." }
  }
  func install() {
    guard !installing, owner?.call == nil else { return }
    let alert = NSAlert()
    alert.messageText = "Install Skydive Microphone?"
    alert.informativeText =
      "This Mac audio driver carries your iPhone voice to Skydive. Installation restarts Mac audio and can interrupt calls. macOS will ask for an administrator."
    alert.addButton(withTitle: "Install")
    alert.addButton(withTitle: "Later")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    installing = true
    DispatchQueue.global().async {
      var result = ""
      do { try MicrophoneInstaller.install() } catch { result = error.localizedDescription }
      let message = result
      DispatchQueue.main.async {
        self.installing = false
        self.owner?.lastReason = message
      }
    }
  }
}

private let downloadPage = URL(string: "https://mobile-dive.web.app/download#iphone")!

struct WelcomeView: View {
  let issue: String?
  var body: some View {
    VStack(spacing: 14) {
      if issue == nil, let image = LivePairing.qrImage(downloadPage.absoluteString) {
        Image(nsImage: image).interpolation(.none).resizable().frame(width: 124, height: 124)
          .padding(13).background(.white, in: RoundedRectangle(cornerRadius: 15))
          .accessibilityLabel("Scan with Camera to get Mobile Dive on iPhone")
      } else {
        VoiceOrb(level: 0, live: false, paused: true).frame(width: 150, height: 150)
      }
      Text(issue == nil ? "Meet Mobile Dive" : "Let’s reconnect")
        .font(.system(size: 31, weight: .semibold)).tracking(-0.8)
      Text(issue ?? "Scan with your iPhone camera to get Mobile Dive on TestFlight. Already installed? Pair below.")
        .multilineTextAlignment(.center).font(.system(size: 15)).lineSpacing(3)
        .frame(width: 362).foregroundStyle(DiveStyle.mid)
      VStack(alignment: .leading, spacing: 14) {
        Label("Unlock both devices on the same Wi-Fi.", systemImage: "wifi")
        Label {
          Text("In iPhone Settings → Privacy & Security, turn on Developer Mode.").fixedSize(horizontal: false, vertical: true)
        } icon: { Image(systemName: "iphone") }
      }.font(.system(size: 14, weight: .medium)).lineSpacing(2)
        .padding(18).background(DiveStyle.raised, in: RoundedRectangle(cornerRadius: 15))
      Button("Pair iPhone") { NSApp.stopModal(withCode: .OK) }
        .buttonStyle(DiveButton(primary: true, height: 42)).keyboardShortcut(.defaultAction)
      HStack {
        Link("Get the iPhone app on TestFlight", destination: downloadPage).foregroundStyle(DiveStyle.accent)
        Spacer()
        Button("Quit") { NSApp.stopModal(withCode: .cancel) }.keyboardShortcut(.cancelAction)
      }.buttonStyle(.plain).foregroundStyle(DiveStyle.mid)
    }
    .padding(.horizontal, 42).padding(.vertical, 28)
    .frame(width: 480).background(DiveStyle.base).clipped().foregroundStyle(.white)
    .tint(DiveStyle.accent).preferredColorScheme(.dark)
  }
  static func present(issue: String?) -> Bool {
    let panel = NSPanel(contentViewController: NSHostingController(rootView: WelcomeView(issue: issue)))
    panel.title = "Mobile Dive"
    panel.titleVisibility = .hidden
    panel.styleMask = [.titled, .fullSizeContentView]
    panel.titlebarAppearsTransparent = true
    panel.backgroundColor = NSColor(DiveStyle.base)
    panel.isReleasedWhenClosed = false
    panel.center()
    NSApp.activate(ignoringOtherApps: true)
    defer { panel.orderOut(nil) }
    return NSApp.runModal(for: panel) == .OK
  }
}

struct DashboardView: View {
  @ObservedObject var model: LiveDashboard
  var body: some View {
    VStack(spacing: 21) {
      if let qr = model.qr { pairing(qr) }
      else if model.showingGuide { MacSetupGuide(model: model) }
      else { home }
    }
    .padding(.horizontal, 28).padding(.top, 39).padding(.bottom, 23)
    .frame(width: 552, height: 608).background {
      ZStack(alignment: .topTrailing) {
        DiveStyle.base
        RadialGradient(colors: [DiveStyle.accent.opacity(0.085), .clear],
                       center: .topTrailing, startRadius: 12, endRadius: 322)
      }.ignoresSafeArea()
    }.preferredColorScheme(.dark).foregroundStyle(.white).tint(DiveStyle.accent)
  }
  private var subtitle: String {
    if !model.online { return "Check Wi-Fi and Local Network access on this Mac." }
    if !model.connected {
      return model.travel ? "Keep your iPhone unlocked and Tailscale connected. Retrying control…"
                          : "Unlock your phone and join the same Wi-Fi."
    }
    if model.paused { return "Review the Usage prompt in Skydive on your Mac." }
    if model.ready { return "Start a live session from your iPhone." }
    return "Try the viewer now. Add voice when you’re ready."
  }
  private var home: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 10) {
        DiveMark(height: 23)
        Text("Mobile Dive").font(.system(size: 16, weight: .semibold)).tracking(-0.35)
        Spacer()
        Button("Setup guide", systemImage: "book") { model.showingGuide = true }
          .buttonStyle(.plain).font(.system(size: 13, weight: .medium))
          .foregroundStyle(DiveStyle.mid).help("Review all steps and remote access (⌘,)")
      }
      HStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 8) {
          Text(model.connected ? (model.paused ? "Skydive paused" : model.ready ? "Ready for voice" : "iPhone connected") : "Looking for iPhone")
            .font(.system(size: 29, weight: .semibold)).tracking(-0.9)
          Text(subtitle).font(.system(size: 14)).foregroundStyle(DiveStyle.mid)
            .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
        Button {
          guard let owner = model.owner, owner.call == nil, owner.delayed == nil else { return }
          owner.lastReason = ""
          model.note = ""
        } label: {
          VoiceOrb(level: 0, live: false, paused: true)
            .frame(width: 110, height: 110).contentShape(Circle())
        }
        .buttonStyle(.plain).accessibilityLabel("Dismiss session message")
        .accessibilityHidden(model.note.isEmpty)
      }
      VStack(spacing: 0) {
        row("iphone", "iPhone control", model.connected ? model.route : "Waiting for Wi-Fi",
            model.connected, "Help", { model.step = .control; model.showingGuide = true })
        rule
        row("waveform", "Voice input",
            model.mic.isEmpty ? "Use the included Mac audio driver" :
              model.mic.hasPrefix("Skydive") ? "Skydive Microphone" : "Skywire Microphone",
            !model.mic.isEmpty, model.installing ? "Installing…" : "Install", model.install,
            offer: model.mic.hasPrefix("Skywire"))
        rule
        row("cursorarrow.click.2", "Accessibility",
            model.ax ? "Mac controls enabled" : "Let Mobile Dive start Skydive voice",
            model.ax, "Allow", model.grant)
        rule
        row("waveform.circle", "Skydive",
            model.paused ? "Paused at a usage limit" : model.sky ? "Running on this Mac" : "Open through ChatGPT and sign in",
            model.sky && !model.paused, model.paused ? "Review" : "Open", model.launch)
      }.padding(.horizontal, 17)
        .background(DiveStyle.raised, in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(DiveStyle.subtle))
      if !model.online {
        HStack {
          Text("Privacy & Security → Local Network").font(.system(size: 13))
          Spacer()
          Button("Settings") {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
          }
          Button("Retry") { model.owner?.retryNearby() }
        }.foregroundStyle(DiveStyle.mid)
      } else {
      HStack(alignment: .top, spacing: 7) {
        Image(systemName: model.note.isEmpty ? "info.circle" : "bell")
        Text(model.note.isEmpty
             ? (model.ready ? "For voice, close the viewer and share the entire iPhone screen with the microphone on." :
                "Choose Pair iPhone to link screen sharing and voice. View iPhone works without voice setup.")
             : model.note).lineSpacing(2).lineLimit(3)
      }.font(.system(size: 13)).foregroundStyle(DiveStyle.mid)
      }
      Spacer(minLength: 0)
      HStack(spacing: 12) {
        Button("Pair iPhone", systemImage: "qrcode", action: model.pair)
          .buttonStyle(DiveButton(height: 42)).disabled(!model.online || model.travelBusy)
        Button("View iPhone", systemImage: "iphone") { model.owner?.viewPhone() }
          .buttonStyle(DiveButton(primary: true, height: 42))
          .disabled(!model.connected || model.installing || model.travelBusy)
          .help("Open the interactive viewer without starting voice (⌘I)")
      }
    }
  }
  private var rule: some View { Rectangle().fill(DiveStyle.subtle).frame(height: 1).padding(.leading, 38) }

  func row(_ icon: String, _ label: String, _ subtitle: String, _ done: Bool, _ title: String,
           _ action: @escaping () -> Void, offer: Bool = false) -> some View {
    HStack(spacing: 14) {
      Image(systemName: icon).font(.system(size: 19, weight: .medium)).frame(width: 24)
        .foregroundStyle(done ? Color.white : DiveStyle.accent)
      VStack(alignment: .leading, spacing: 3) {
        Text(label).font(.system(size: 14, weight: .semibold))
        Text(subtitle).font(.system(size: 13)).foregroundStyle(DiveStyle.mid)
      }
      Spacer()
      if !done || offer {
        Button(title, action: action).buttonStyle(DiveButton(height: 31))
          .frame(width: model.installing ? 101 : 74).disabled(model.installing)
      }
      if done {
        Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(DiveStyle.mint)
          .accessibilityLabel("Ready")
      }
    }.frame(height: 61)
  }

  func pairing(_ qr: NSImage) -> some View {
    VStack(spacing: 15) {
      Text("Pair your iPhone").font(.system(size: 29, weight: .semibold)).tracking(-0.8)
      Text("In Mobile Dive on iPhone, tap Scan pairing code.\nConfirm this Mac’s name on your phone.")
        .font(.system(size: 15)).lineSpacing(3).multilineTextAlignment(.center).foregroundStyle(DiveStyle.mid)
      Image(nsImage: qr).interpolation(.none).resizable().frame(width: 252, height: 252)
        .padding(22).background(.white, in: RoundedRectangle(cornerRadius: 20))
        .accessibilityLabel("Private pairing code")
      Label("Keep this code private. It hides after a minute.", systemImage: "lock")
        .foregroundStyle(DiveStyle.mid)
      HStack {
        Link("Get the iPhone app", destination: downloadPage).foregroundStyle(DiveStyle.accent)
        Spacer()
        Button("Done") { model.qr = nil }.buttonStyle(DiveButton(primary: true)).frame(width: 98)
          .keyboardShortcut(.cancelAction)
      }
    }
  }
}

struct MacSetupGuide: View {
  @ObservedObject var model: LiveDashboard
  private var step: SetupStep { model.step }
  private let steps = SetupStep.allCases
  private var index: Int { step.rawValue }
  var body: some View {
    VStack(alignment: .leading, spacing: 17) {
      HStack {
        Button("Dashboard", systemImage: "chevron.left") {
          model.showingGuide = false
        }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
        Spacer()
        Menu("Step \(index + 1) of \(steps.count)") {
          ForEach(steps) { choice in
            Button(choice.title, systemImage: choice.symbol) { model.step = choice }
          }
        }.fixedSize()
      }
      HStack(spacing: 4) {
        ForEach(steps) { item in
          Capsule().fill(item == step ? DiveStyle.accent : DiveStyle.subtle).frame(height: 4)
        }
      }.accessibilityHidden(true)
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          HStack(spacing: 10) {
            Image(systemName: step.symbol).foregroundStyle(DiveStyle.accent).font(.system(size: 24))
            Text(step.title).font(.system(size: 26, weight: .semibold)).tracking(-0.5)
          }.accessibilityAddTraits(.isHeader)
          Text(step.summary).font(.system(size: 15)).foregroundStyle(DiveStyle.mid).lineSpacing(2)
          VStack(alignment: .leading, spacing: 14) {
            ForEach(step.instructions.indices, id: \.self) { i in
              HStack(alignment: .top, spacing: 12) {
                Text("\(i + 1)").font(.system(size: 13, weight: .semibold))
                  .foregroundStyle(DiveStyle.accent).frame(width: 24, height: 24)
                  .background(DiveStyle.accent.opacity(0.1), in: Circle())
                Text(step.instructions[i]).font(.system(size: 14)).lineSpacing(2).padding(.top, 2)
              }.accessibilityElement(children: .combine)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(17).background(DiveStyle.raised, in: RoundedRectangle(cornerRadius: 15))
          if step == .remote { remote }
          if step == .network { Link("Get both apps", destination: downloadPage) }
          if step == .pair {
            Button("Pair iPhone", action: model.pair).disabled(!model.online)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.id(index)
      HStack {
        if step != .remote {
          Button("Away from home", systemImage: "globe") { model.step = .remote }
            .buttonStyle(.plain).foregroundStyle(DiveStyle.mid)
        }
        Spacer()
        Button("Back") { if index > 0 { model.step = steps[index-1] } }
          .buttonStyle(DiveButton()).frame(width: 85).disabled(index == 0)
        Button(index == steps.count - 1 ? "Done" : "Next") {
          if index == steps.count - 1 { model.showingGuide = false }
          else { model.step = steps[index+1] }
        }.keyboardShortcut(.defaultAction).buttonStyle(DiveButton(primary: true)).frame(width: 93)
      }
    }
  }
  private var remote: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Link("Get Tailscale", destination: URL(string: "https://tailscale.com/download/mac")!)
        Spacer()
        if model.travel {
          Button("Pair iPhone", action: model.pair).disabled(!model.online)
        }
        Button(model.travelBusy ? "Updating…" : model.travel ? "Disable remote access" : "Enable remote access") {
          model.owner?.setTravel(!model.travel)
        }.disabled(model.travelBusy || model.installing)
      }
      if model.travel && !model.wifi {
        HStack {
          Text("Wi-Fi discovery is unavailable. Check Local Network access on your Mac.")
            .foregroundStyle(DiveStyle.mid).fixedSize(horizontal: false, vertical: true)
          Button("Retry") { model.owner?.retryNearby() }.disabled(model.travelBusy)
        }
      }
      Text(model.travelNote.isEmpty ?
        (model.travel ? (model.travelReady && model.remote ? "Connected via Tailscale" : "Waiting for Tailscale") :
           "Off. Your phone can still connect over the same Wi-Fi.") : model.travelNote)
        .foregroundStyle(DiveStyle.mid).lineSpacing(2)
    }
  }
}
