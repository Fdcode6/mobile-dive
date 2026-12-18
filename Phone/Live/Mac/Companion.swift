import AppKit
import CryptoKit
import ImageIO
import SwiftUI
#if LIVE_UPDATES
import Sparkle
#endif

extension PhoneConfig {
  var liveConfig: LiveConfig {
    // The original salt is part of the protocol. Changing it would invalidate existing pairings.
    let derived = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: pairing),
      salt: Data("Skydive Live media v1".utf8), info: Data((macID + "/" + peerID).utf8),
      outputByteCount: 32)
    return LiveConfig(
      host: liveHost, phone: livePhone, name: Host.current().localizedName ?? "Mac",
      secret: derived.withUnsafeBytes { Data($0).base64EncodedString() })
  }
}

final class Companion: NSObject, NSApplicationDelegate, NSWindowDelegate {
  #if LIVE_UPDATES
  private var updates: SPUStandardUpdaterController?
  @objc private func toggleUpdates(_ sender: NSMenuItem) {
    guard let updater = updates?.updater else { return }
    let enabled = sender.state != .on
    updater.automaticallyChecksForUpdates = enabled
    updater.automaticallyDownloadsUpdates = enabled
    sender.state = enabled ? .on : .off
  }
  #endif
  weak var attached: PhoneService?
  var service: PhoneService { attached! }
  let model = LiveDashboard()
  var panel: NSWindow!
  var button: NSStatusItem!
  var listener: LiveLink?
  var call: VoiceCall?
  var localOnline = false, remoteOnline = false
  var online = false, shutting = false, answersSupported = false, preparing = false
  var retry = 0.0, update = 0.0, qrUntil = 0.0
  var delayed: (AudioBridge, Session?)?
  var lastReason = ""
  private var observedSky: Session?
  private var nextUsageCheck = 0.0
  private func activeSkydive() -> Session? {
    if let observedSky, !observedSky.sky.isTerminated { return observedSky }
    observedSky = nil
    guard let app = Setup.apps(Setup.skyID).first,
          (try? Setup.verify(app, Setup.skyID)) != nil else { return nil }
    let session = Session(app)
    observedSky = session
    return session
  }
  private func updateUsage(_ paused: Bool) {
    if model.paused != paused { model.paused = paused }
    if !paused, lastReason == VoiceReadiness.usagePaused.correction { lastReason = "" }
  }
  var stats = LiveMetrics()
  static func launch() throws {
    signal(SIGPIPE, SIG_IGN)
    umask(0o077)
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.appearance = NSAppearance(named: .darkAqua)
    try FileManager.default.createDirectory(
      at: PhoneConfig.folder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let path = PhoneConfig.folder.appendingPathComponent("live.log").path
    let log = open(path, O_CREAT | O_APPEND | O_WRONLY | O_NOFOLLOW, 0o600)
    if log >= 0 {
      dup2(log, STDERR_FILENO)
      close(log)
    }
    do {
      if let r = PhoneIO.call("status"), r["running"] as? Bool == true {
        throw Failure(
          "A phone service is already running. End its session and stop it on Wi-Fi before opening Mobile Dive. A cellular connection may not recover until you rejoin Wi-Fi."
        )
      }
      let c: PhoneConfig
      do { c = try PhoneConfig.read() } catch let e as Failure
        where e.kind == "phone_pairing" && e.code == 69
      {
        var issue: String?
        while true {
          guard WelcomeView.present(issue: issue) else { return }
          do {
            try PhoneCLI.pair([], companion: true)
            break
          } catch {
            issue = (error as? Failure)?.message ?? error.localizedDescription
          }
        }
        c = try PhoneConfig.read()
      }
      let server = PhoneService(c)
      let companion = Companion()
      companion.attached = server
      server.companion = companion
      app.delegate = companion
      try server.serve()
    } catch {
      let alert = NSAlert()
      alert.messageText = "Mobile Dive couldn’t start"
      alert.informativeText = (error as? Failure)?.message ?? error.localizedDescription
      alert.runModal()
    }
  }
  func present() {
    let main = NSMenu()
    let root = NSMenuItem()
    main.addItem(root)
    let menu = NSMenu()
    root.submenu = menu
    menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
      .target = self
    #if LIVE_UPDATES
    #if !LIVE_ADHOC
    if Bundle.main.object(forInfoDictionaryKey: "LiveDevelopmentTarget") == nil {
      let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
      updates = controller
      menu.addItem(withTitle: "Check for Updates…", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "").target = controller
      let toggle = menu.addItem(withTitle: "Automatic Updates", action: #selector(toggleUpdates(_:)), keyEquivalent: "")
      toggle.target = self
      toggle.state = controller.updater.automaticallyChecksForUpdates && controller.updater.automaticallyDownloadsUpdates ? .on : .off
    }
    #endif
    #endif
    menu.addItem(.separator())
    menu.addItem(withTitle: "View iPhone", action: #selector(viewPhone), keyEquivalent: "i")
      .target = self
    menu.addItem(withTitle: "Show Mobile Dive", action: #selector(show), keyEquivalent: "0")
      .target = self
    menu.addItem(
      withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    menu.addItem(.separator())
    menu.addItem(withTitle: "Quit Mobile Dive", action: #selector(quit), keyEquivalent: "q")
      .target = self
    NSApp.mainMenu = main
    let edits = NSMenuItem()
    main.addItem(edits)
    let edit = NSMenu(title: "Edit")
    edits.submenu = edit
    for (title, sel, key) in [
      ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"),
      ("Select All", "selectAll:", "a"),
    ] {
      edit.addItem(withTitle: title, action: NSSelectorFromString(sel), keyEquivalent: key)
    }
    button = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    button.button?.image = NSImage(
      systemSymbolName: "waveform.circle", accessibilityDescription: "Mobile Dive")
    button.button?.target = self
    button.button?.action = #selector(show)
    panel = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 552, height: 608),
      styleMask: [.closable, .miniaturizable, .titled, .fullSizeContentView], backing: .buffered,
      defer: false)
    panel.isReleasedWhenClosed = false
    panel.title = "Mobile Dive"
    panel.sharingType = .none
    panel.titlebarAppearsTransparent = true
    panel.titleVisibility = .hidden
    panel.delegate = self
    panel.backgroundColor = NSColor(DiveStyle.base)
    model.owner = self
    panel.contentView = NSHostingView(rootView: DashboardView(model: model))
    panel.center()
    show()
    DispatchQueue.main.async { self.bind() }
    // Show a useful manual viewer first. Only the Allow button requests Accessibility.
    Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in self?.tick() }
    service.log("Companion launched")
    if let i = arguments.firstIndex(of: "--provision"), i + 1 < arguments.count {
      deliver(to: arguments[i + 1])
    }
  }
  func deliver(to target: String) {
    let config = service.config.liveConfig
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let ok = (try? LivePairing.install(config, target: target)) != nil
      DispatchQueue.main.async {
        self?.service.log(ok ? "iPhone pairing delivered" : "iPhone pairing unavailable")
        if !ok { self?.lastReason = "Use Pair iPhone to scan a code." }
      }
    }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if !shutting { service.shutdown() }
    return .terminateLater
  }
  func windowWillClose(_ notification: Notification) {
    model.showingGuide = false
    model.qr = nil
  }
  @objc func viewPhone() {
    guard !shutting, !model.travelBusy, !preparing else { return }
    if service.canvas != nil { show(); return }
    if let why = service.admit() {
      lastReason = why == "busy" ? "Finishing the previous session. Try again in a moment."
        : why == "unlock_mac" ? "Unlock your Mac to view the phone."
        : "Unlock your iPhone, rejoin the same Wi-Fi and allow Local Network access."
      model.note = lastReason
      show()
      return
    }
    service.start(nil)
  }

  func willOpenViewer() {
    lastReason = ""
    model.qr = nil
    model.showingGuide = false
    panel.orderOut(nil)
  }

  func viewerClosed(_ reason: String, manual: Bool) {
    guard !shutting else { return }
    if manual {
      switch reason {
      case "cancelled": lastReason = "Viewer closed. Allow a few seconds before starting a voice session."
      case "turn phone upright": lastReason = "Turn your iPhone upright and reopen the viewer."
      default: lastReason = "Viewer disconnected. Unlock your iPhone and check the connection."
      }
      model.note = lastReason
    }
    show()
  }

  @objc func showSettings() {
    model.qr = nil
    model.showingGuide = true
    NSApp.setActivationPolicy(.regular)
    panel.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  @objc func show() {
    NSApp.setActivationPolicy(.regular)
    if let canvas = service.canvas {
      canvas.window.makeKeyAndOrderFront(nil)
    } else {
      panel.makeKeyAndOrderFront(nil)
    }
    NSApp.activate(ignoringOtherApps: true)
  }
  @objc func quit() { service.shutdown() }
  func shutdown() {
    shutting = true
    end("Stopped")
    listener?.stop()
    if let (mic, s) = delayed {
      if s?.item("Stop Voice") == nil && s?.item("Cancel voice connection") == nil
        && !mic.anyInputClient
      {
        mic.stop()
        delayed = nil
      } else {
        model.note = "Finish voice in Skydive before quitting."
        panel.makeKeyAndOrderFront(nil)
      }
    }
  }
  static func jpeg(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let w = properties[kCGImagePropertyPixelWidth] as? Int,
      let h = properties[kCGImagePropertyPixelHeight] as? Int,
      (1...806).contains(w), h > w, h <= 2400
    else { return nil }
    return CGImageSourceCreateImageAtIndex(
      source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
  }
  func bind() {
    guard !shutting, listener == nil, call == nil, now() >= retry else { return }
    let link = LiveLink(config: service.config.liveConfig, server: true)
    listener = link
    var decoder = LiveDecoder()
    let slot = DispatchSemaphore(value: 1)
    var needKey = true
    var requested = 0.0
    link.onRoutes = { [weak self, weak link] local, remote in
      DispatchQueue.main.async {
        guard let self, let link, self.listener === link else { return }
        self.localOnline = local
        self.remoteOnline = remote
        self.online = local || remote
      }
    }
    link.assessProbe = { [weak self, weak link] peer, reply in
      DispatchQueue.main.async {
        guard let self, let link, self.listener === link else { return }
        self.assessReadiness(peer, reply)
      }
    }
    link.onConnected = { [weak self, weak link] in
      DispatchQueue.main.async {
        guard let self, let link, self.listener === link else { return }
        guard !self.shutting, !self.model.travelBusy, !self.model.installing, self.service.canvas == nil else {
          self.reject(link, "Finish setup or close the viewer on your Mac first.")
          return
        }
        self.preparing = true
        self.answersSupported = false
        self.service.prepareControl(for: link) { [weak self, weak link] ready in
          guard let self, let link, self.listener === link, self.preparing else { return }
          self.preparing = false
          if ready { self.accept(link) }
          else { self.reject(link, VoiceReadiness.controlUnavailable(remote: link.usingTailscale)) }
        }
      }
    }
    link.onRecovery = { [weak self, weak link] connected in
      if connected { decoder = LiveDecoder() }
      needKey = true
      requested = 0
      DispatchQueue.main.async {
        guard let self, let link, self.listener === link else { return }
        guard let call = self.call, call.wire === link else {
          self.preparing = false
          self.reject(link, "Start sharing again when both devices are connected.")
          return
        }
        call.recovery(connected)
      }
    }
    link.onMetrics = { [weak self, weak link] stats in
      DispatchQueue.main.async {
        guard let self, let link, self.listener === link else { return }
        self.stats = stats
      }
    }
    link.onMessage = { [weak self, weak link] kind, data in
      guard let link else { return }
      if kind == .keyframe || kind == .video {
        if kind == .keyframe { needKey = false }
        let isJPEG = kind == .keyframe && data.starts(with: [0xff, 0xd8, 0xff])
        let picture: CGImage?
        if isJPEG {
          needKey = true
          picture = Self.jpeg(data)
        } else {
          picture = needKey ? nil : try? decoder.decode(data)
        }
        if let image = picture {
          guard slot.wait(timeout: .now()) == .success else { return }
          let arrival = now()
          DispatchQueue.main.async {
            defer { slot.signal() }
            guard let call = self?.call, call.wire === link, now() - arrival < 0.6 else { return }
            if isJPEG { call.jpegCount += 1 }
            call.picture(image)
          }
        } else {
          needKey = true
          if now() - requested > 0.4 {
            requested = now()
            link.send(.requestKeyframe, Data())
          }
        }
      } else if kind == .status {
        DispatchQueue.main.async {
          guard let self, self.listener === link else { return }
          if data == LiveAnswer.support {
            self.answersSupported = true
            self.call?.window.ui.canReply = true
          } else if let id = LiveAnswer.acknowledged(data) {
            self.call?.window.ui.acknowledge(id)
          }
        }
      } else if kind == .audio {
        let arrival = now()
        DispatchQueue.main.async {
          guard let call = self?.call, call.wire === link, now() - arrival < 0.25 else { return }
          call.sound(data)
        }
      }
    }
    link.onEnd = { [weak self, weak link] reason in
      DispatchQueue.main.async {
        guard let self, let link, self.listener === link else { return }
        self.preparing = false
        self.online = false
        self.listener = nil
        self.retry = now() + 0.45
        if self.call != nil {
          self.end(reason)
        } else {
          self.retry = now() + 2
          if self.lastReason.isEmpty { self.lastReason = reason }
        }
      }
    }
    link.start()
  }
  // A test may refresh a stale control route, just like the idle monitor.
  // Never invoke Skydive, prompt, change the mic, or send an input here.
  private func assessReadiness(_ peer: String?, _ reply: @escaping (VoiceReadiness) -> Void) {
    guard !shutting, !model.installing, !model.travelBusy, delayed == nil,
          call == nil, !preparing, service.child == nil else { reply(.busy); return }
    guard service.canvas == nil else { reply(.closeViewer); return }
    guard !Self.desktopLocked else { reply(.unlockMac); return }
    guard AudioBridge.available else { reply(.microphone); return }
    guard AXIsProcessTrusted() && CGPreflightPostEventAccess() else { reply(.accessibility); return }
    if let sky = activeSkydive() {
      let paused = sky.pausedForUsage
      updateUsage(paused)
      if paused { reply(.usagePaused); return }
      if !sky.idle() || sky.item("Stop Skydive and Hide Composer") != nil {
        reply(.skydiveBusy)
        return
      }
    }
    // A paired phone can reach this listener even if the independent
    // control tunnel broke during a network transition. Verify it first.
    let remote = peer == nil
    if service.ready && (!remote || (!service.monitoring && now() - service.lastProbe < 3)) {
      reply(.ready)
      return
    }
    if service.status == "pairing_refused" { reply(.pairing); return }
    service.noteNearbyPeer(peer)
    service.tick(force: true)
    let until = now() + 3.5
    func check() {
      if self.shutting || self.preparing || self.service.canvas != nil { reply(.busy); return }
      if self.service.ready && (!remote || !self.service.monitoring) { reply(.ready); return }
      if now() >= until || !self.service.monitoring {
        reply(self.service.status == "pairing_refused" ? .pairing : .reconnect)
        return
      }
      DispatchQueue.main.asyncAfter(deadline: .now()+0.1, execute: check)
    }
    check()
  }
  private static var desktopLocked: Bool {
    ((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool) == true
  }

  func reject(_ link: LiveLink, _ reason: String) {
    lastReason = reason
    service.log("Live declined · " + reason)
    link.send(.status, Data(reason.utf8))
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { link.stop() }
  }
  func accept(_ link: LiveLink) {
    guard !shutting, !model.installing, delayed == nil, service.admit() == nil, service.ready else {
      reject(
        link,
        service.canvas != nil
          ? "Another task is active." : "Check your Mac and connect the iPhone on Wi-Fi.")
      return
    }
    guard AudioBridge.available, AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
      reject(link, "Complete setup in Mobile Dive on the Mac.")
      show()
      return
    }
    do {
      let voice = try VoiceCall(self, link)
      model.qr = nil
      model.showingGuide = false
      panel.orderOut(nil)
      lastReason = ""
      call = voice
      voice.window.ui.canReply = answersSupported
      service.canvas = voice.window
      service.log("Live · authenticated")
      voice.start()
    } catch { reject(link, "Skydive is busy. Finish its current task first.") }
  }
  func retryNearby() {
    guard !preparing, !model.travelBusy, !shutting, service.canvas == nil else { return }
    let old = listener
    listener = nil
    online = false
    lastReason = ""
    old?.stop()
    retry = now() + 0.45
    service.retryNearby()
  }
  func setTravel(_ enabled: Bool) {
    guard !shutting, !model.travelBusy, !preparing, service.canvas == nil, call == nil,
      !model.installing else { return }
    model.travelBusy = true
    model.travelNote = ""
    service.setTravelEnabled(enabled) { [weak self] result in
      guard let self else { return }
      self.model.travelBusy = false
      switch result {
      case .failure(let issue): self.model.travelNote = issue.message
      case .success:
        self.model.qr = nil
        self.model.travel = self.service.config.hasTailscale
        let old = self.listener
        self.listener = nil
        self.online = false
        old?.stop()
        self.retry = now() + 0.6
        self.model.travelNote = enabled
          ? "Remote access enabled. Scan the updated code on your iPhone."
          : "Remote access off. Use the same Wi-Fi."
      }
    }
  }
  func deferRestore(_ mic: AudioBridge, _ s: Session?) { delayed = (mic, s) }
  func end(_ why: String) { call?.finish(why) }
  func finished(_ session: VoiceCall, _ why: String) {
    guard session === call else { return }
    lastReason = why
    service.log("Live · " + why)
    service.canvas = nil
    service.nextTask = now() + 1
    service.lastProbe = -100
    call = nil
    listener = nil
    online = false
    let link = session.wire
    retry = now() + 0.7
    link.send(.status, Data(why.utf8))
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { link.stop() }
    if !shutting { show() }
  }
  func tick() {
    if let (mic, s) = delayed,
      !mic.anyInputClient && s?.item("Stop Voice") == nil
        && s?.item("Cancel voice connection") == nil
    {
      mic.stop()
      delayed = nil
    }
    guard !shutting else { return }
    if let call {
      call.tick()
      return
    }
    if now() - update < 0.7 { return }
    update = now()
    bind()
    if model.qr != nil && now() > qrUntil { model.qr = nil }
    model.online = online
    model.wifi = online && localOnline
    model.remote = online && remoteOnline
    model.travel = service.config.hasTailscale
    model.route = service.routeName
    model.travelReady = service.travelReady
    model.connected = service.ready
    model.ax = AXIsProcessTrusted() && CGPreflightPostEventAccess()
    model.mic = AudioBridge.availableUID ?? ""
    let sky = activeSkydive()
    model.sky = sky != nil
    if model.ax, panel.isVisible, now() >= nextUsageCheck {
      nextUsageCheck = now() + 3
      updateUsage(sky?.pausedForUsage == true)
    }
    model.note = delayed != nil ? "Stop Voice in Skydive to restore the microphone." : lastReason
  }
  func report() -> [String: Any] {
    [
      "wifi_listening": online && localOnline, "remote_listening": online && remoteOnline,
      "usage_paused": model.paused, "live_listening": online, "answer_received": call?.window.ui.replyState == "Received on iPhone", "voice": call?.lastState ?? "idle",
      "live_audio": call?.audioBlocks ?? 0, "jpeg_frames": call?.jpegCount ?? 0,
      "live_signal": call?.signalBlocks ?? 0, "live_rtt_ms": call != nil ? stats.rttMs : 0,
      "live_driver": AudioBridge.availableUID ?? "missing",
      "live_access": AXIsProcessTrusted() && CGPreflightPostEventAccess(),
      "live_restoring": delayed != nil, "last_live": lastReason,
    ]
  }
}

#if LIVE_UPDATES
extension Companion: SPUUpdaterDelegate {
  func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
    call == nil && !preparing && delayed == nil && attached?.canvas == nil
  }
}
#endif
