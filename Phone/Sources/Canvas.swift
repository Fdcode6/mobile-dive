import AppKit
import SwiftUI
import CoreVideo
import RoamRunDevice

// Each watch has its own large-stack reader. Decode in order, keep at most
// one pending image on the main queue and never write a screen to disk.
final class PhoneVideo: @unchecked Sendable {
  let link: DeviceSession
  let lock = NSLock()
  private var closed = false, pending = false
  private var latest: CVPixelBuffer?
  private var lastDisplay = 0.0
  private var decoder = LiveDecoder()
  private var width = 0, height = 0, errors = 0
  var show: ((CGImage, FrameSpace) -> Void)?
  var failed: (() -> Void)?
  init(_ session: DeviceSession) { link = session }
  func stop() { lock.withLock { closed = true; latest = nil } }
  var ended: Bool { lock.withLock { closed } }
  func begin() {
    let thread = Thread { [self] in
      do {
        let (reader, w, h) = try link.liveStream()
        defer { sky_watch_close(reader) }
        width = w
        height = h
        while !ended {
          let rc = sky_watch_read(reader, Unmanaged.passUnretained(self).toOpaque()) { ctx, p, n in
            guard let ctx, let p, n > 0 else { return false }
            let feed = Unmanaged<PhoneVideo>.fromOpaque(ctx).takeUnretainedValue()
            return autoreleasepool { feed.receive(Data(bytes: p, count: n)) }
          }
          if rc < 0 || errors > 12 { break }
        }
      } catch { stderrWrite("Stream unavailable (\(error)). Trying still frames.\n") }
      if !ended {
        stderrWrite("Switching to still frames.\n")
        while !ended {
          do {
            let image = try link.look()
            let space: FrameSpace = image.fellBack == nil ? .native : .upright(image.way)
            DispatchQueue.main.async { if !self.ended { self.show?(image.image, space) } }
            Thread.sleep(forTimeInterval: 0.4)
          } catch {
            stderrWrite("Still frame failed: \(error)\n")
            break
          }
        }
      }
      DispatchQueue.main.async { if !self.ended { self.failed?() } }
    }
    thread.stackSize = 8 << 20
    thread.qualityOfService = .userInitiated
    thread.start()
  }
  // CoreDevice controls its own HEVC rate. Decode every dependency in order,
  // but only convert, crop and hand off the newest frame at each display slot.
  // Retain the final frame of a burst even when the phone then goes still.
  private func presentLatest() {
    let pixels: CVPixelBuffer? = lock.withLock {
      pending = false
      lastDisplay = now()
      defer { latest = nil }
      return closed ? nil : latest
    }
    guard let pixels, let image = try? LiveDecoder.image(pixels),
          let cropped = cut(image, to: (width, height)) else { return }
    show?(cropped, .native)
  }

  func receive(_ data: Data) -> Bool {
    do {
      let pixels = try decoder.decodePixels(data)
      let w = CVPixelBufferGetWidth(pixels), h = CVPixelBufferGetHeight(pixels)
      guard fit((w,h), to: (width,height)) != nil else {
        if errors == 0 { stderrWrite("Frame mismatch \(w)x\(h) / \(width)x\(height)\n") }
        errors += 1
        return false
      }
      errors = 0
      let delay: Double? = lock.withLock {
        guard !closed else { return nil }
        latest = pixels
        if pending { return nil }
        pending = true
        return max(0, lastDisplay + 1.0 / 20 - now())
      }
      if let delay {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.presentLatest() }
      }
      return true
    } catch {
      if errors == 0 { stderrWrite("Decoder: \(error)\n") }
      errors += 1
      decoder = LiveDecoder()
      return false
    }
  }
}
final class PhoneSurface: NSView {
  var down: CGPoint?
  var touch: ((CGPoint, CGPoint) -> Void)?
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  func point(_ e: NSEvent) -> CGPoint? {
    let p = convert(e.locationInWindow, from: nil)
    guard bounds.contains(p) else { return nil }
    return CGPoint(x: p.x / bounds.width, y: p.y / bounds.height)
  }
  override func mouseDown(with e: NSEvent) {
    window?.makeFirstResponder(nil)
    down = point(e)
  }
  override func mouseUp(with e: NSEvent) {
    defer { down = nil }
    if let p = down, let q = point(e) { touch?(p, q) }
  }
  var lastWheel = Date.distantPast
  override func scrollWheel(with e: NSEvent) {
    guard Date().timeIntervalSince(lastWheel) > 0.55, abs(e.scrollingDeltaY) > 0.4 else { return }
    lastWheel = Date()
    let y: CGFloat = e.scrollingDeltaY > 0 ? 0.31 : 0.69
    touch?(CGPoint(x: 0.54, y: y), CGPoint(x: 0.54, y: 1 - y))
  }
}
final class PhoneCanvas: NSObject, NSWindowDelegate {
  static let viewerTitle = "Mobile Dive · iPhone"
  let window: NSWindow
  let surface = PhoneSurface()
  let ui = ViewerModel()
  var onAnswer: ((String, UUID) -> Void)?
  let queue = DispatchQueue(label: "skydive.touch", qos: .userInitiated)
  let feed: PhoneVideo
  var onReady: (() -> Void)?, onEnd: ((String) -> Void)?
  var live = false, ended = false
  var pending = 0, actions = 0
  var frames = 0
  var lastPicture = 0.0
  private(set) var orientation = FrameOrientation()
  private(set) var orientationPending = false
  var way: UInt8 { orientation.displayed?.way ?? 0 }
  private var shown = (width: 0, height: 0)
  private let fullHeight: CGFloat
  let freshness = VoiceFreshness()
  var voiceState = "Connecting"
  var inputEnabled = false {
    didSet {
      surface.down = nil
      ui.enabled = inputEnabled && live && !ended && !orientationPending
    }
  }
  let voice: Bool
  init(session: DeviceSession, request: String?, voice: Bool = false) {
    self.voice = voice
    feed = PhoneVideo(session)
    let area = NSScreen.main!.visibleFrame
    let h = area.height - 28
    fullHeight = h
    let w = round((h - 28) * 402 / 874)
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: w + 308, height: h),
      styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    super.init()
    window.title = Self.viewerTitle
    window.titleVisibility = .hidden
    window.isReleasedWhenClosed = false
    window.titlebarAppearsTransparent = true
    window.delegate = self
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = NSColor(srgbRed: 0.059, green: 0.058, blue: 0.068, alpha: 1)
    window.center()
    if voice { window.level = .floating }
    let root = window.contentView!
    ui.canvas = self
    let sidebar = NSHostingView(rootView: ViewerPanel(model: ui, voice: voice, task: request, height: h))
    sidebar.frame = NSRect(x: 0, y: 0, width: 294, height: h)
    root.addSubview(sidebar)
    surface.frame = NSRect(x: 294, y: 14, width: w, height: h - 28)
    surface.setAccessibilityElement(true)
    surface.setAccessibilityRole(.image)
    surface.setAccessibilityLabel("Live iPhone screen. Click to tap or drag to swipe.")
    surface.wantsLayer = true
    surface.layer?.backgroundColor = NSColor.black.cgColor
    surface.layer?.cornerRadius = 24
    surface.layer?.masksToBounds = true
    surface.layer?.contentsGravity = .resize
    root.addSubview(surface)
    surface.touch = { [weak self] a, b in self?.touch(from: a, to: b) }
    feed.show = { [weak self] image, space in self?.display(image, space: space) }
    feed.failed = { [weak self] in self?.end("stream lost") }
  }
  func start() {
    NSApp.setActivationPolicy(.regular)
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(nil)
    NSApp.activate(ignoringOtherApps: true)
    if !voice {
      feed.begin()
      watchTurn()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 24) { [weak self] in
      if let self, !self.live { self.end("no picture") }
    }
  }
  private func watchTurn() {
    guard !ended, !voice else { return }
    let started = queryOrientation(read: { [feed] in feed.link.viewerOrientation() },
      completion: { [weak self] in self?.scheduleTurn() })
    if !started { scheduleTurn() }
  }
  // Pause before queueing the read. Input is rejected, never retained behind a slow query.
  @discardableResult
  func queryOrientation(read: @escaping () -> UInt8, completion: @escaping () -> Void = {}) -> Bool {
    guard !ended, !feed.ended, !voice, pending == 0, surface.down == nil,
      !orientationPending else { return false }
    orientationPending = true
    surface.down = nil
    ui.enabled = false
    ui.status = "Checking orientation…"
    queue.async { [weak self] in
      guard let self, !self.feed.ended else { return }
      let answer = read()
      DispatchQueue.main.async { [weak self] in
        guard let self, !self.ended, !self.feed.ended else { return }
        self.orientationPending = false
        self.surface.down = nil
        self.observeOrientation(answer)
        self.ui.enabled = self.live
        self.ui.status = self.live ? "Connected" : "Connecting…"
        completion()
      }
    }
    return true
  }
  private func scheduleTurn() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.watchTurn() }
  }
  func observeOrientation(_ answer: UInt8) {
    guard !ended, !voice else { return }
    orientation.observe(answer)
  }
  /// Fit the picture beside the panel: as tall as the window allows, narrower when it is wide.
  private func layout(_ width: Int, _ height: Int) {
    let area = (window.screen ?? NSScreen.main!).visibleFrame
    let scale = min(max(1, fullHeight - 28) / CGFloat(height), max(1, area.width - 332) / CGFloat(width))
    let w = round(CGFloat(width) * scale), h = round(CGFloat(height) * scale)
    window.setContentSize(NSSize(width: w + 308, height: fullHeight))
    surface.frame = NSRect(x: 294, y: round((fullHeight - h) / 2), width: w, height: h)
    window.center()
  }
  func display(_ source: CGImage, space: FrameSpace = .native) {
    if ended { return }
    // Landscape handling is manual-only; retain the voice viewer's portrait requirement.
    if voice && source.width >= source.height {
      end("turn phone upright")
      return
    }
    let previous = orientation.displayed
    guard let image = orientation.present(source, space: voice ? .native : space,
      swapLandscape: !voice && UserDefaults.standard.bool(forKey: "LiveSwapLandscape")) else { return }
    if !voice && (previous?.quarters != orientation.displayed?.quarters ||
        shown.width != image.width || shown.height != image.height) {
      surface.down = nil
    }
    ui.coordinateEnabled = orientation.displayed?.quarters != nil
    if voice {
      if !live {
        let height = surface.frame.height
        let width = round(height * CGFloat(image.width) / CGFloat(image.height))
        window.setContentSize(NSSize(width: width + 308, height: height + 28))
        surface.frame.size.width = width
        window.center()
      }
    } else if shown.width != image.width || shown.height != image.height {
      shown = (image.width, image.height)
      layout(image.width, image.height)
    }
    frames += 1
    lastPicture = now()
    if voice { freshness.displayed(at: lastPicture) }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    surface.layer?.contents = image
    CATransaction.commit()
    if !live {
      live = true
      ui.status = orientationPending ? "Checking orientation…" : voice ? voiceState : "Connected"
      ui.counter = "Click to tap  ·  Drag to swipe"
      ui.enabled = !orientationPending && (!voice || inputEnabled)
      window.makeKeyAndOrderFront(nil)
      window.makeFirstResponder(nil)
      NSApp.activate(ignoringOtherApps: true)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
        guard let self, !self.ended else { return }
        self.onReady?()
      }
    }
  }
  private var canSend: Bool {
    !ended && live && !orientationPending && pending < 10 &&
      (!voice || (inputEnabled && freshness.canSend(at: now())))
  }
  func send(recoverable: Bool = false, _ op: @escaping (DeviceSession) throws -> Void) {
    guard canSend else { return }
    let at = now()
    let ticket = freshness.ticket(at: at)
    guard !voice || ticket != nil else { return }
    pending += 1
    ui.status = "Sending…"
    queue.async { [weak self] in
      guard let self, !self.feed.ended else { return }
      do {
        if self.voice && (self.freshness.ticket(at: now()) != ticket || now() - at >= 3) {
          DispatchQueue.main.async {
            self.pending -= 1
            if !self.ended { self.ui.status = self.voiceState }
          }
          return
        }
        guard now() - at < 3 else {
          self.feed.stop()
          DispatchQueue.main.async { self.end("input expired") }
          return
        }
        try op(self.feed.link)
        DispatchQueue.main.async {
          self.actions += 1
          self.pending -= 1
          if self.pending == 0 { self.ui.status = self.voice ? self.voiceState : "Connected" }
          self.ui.counter = self.actions == 1 ? "1 action" : "\(self.actions) actions"
        }
      } catch {
        if recoverable {
          DispatchQueue.main.async {
            self.pending -= 1
            self.ui.status = self.voice ? self.voiceState : "Connected"
            self.ui.notify("Couldn’t open app. Try Spotlight.")
          }
          return
        }
        self.feed.stop()
        DispatchQueue.main.async { self.end("input failed") }
      }
    }
  }
  func touch(from a: CGPoint, to b: CGPoint) {
    guard let frame = orientation.displayed,
      let p = frame.native(a), let r = frame.native(b) else { return }
    // Capture one displayed-frame transform before the asynchronous input runs.
    let tap = hypot(a.x - b.x, a.y - b.y) < 0.016
    send { session in
      if tap { try session.tap(x: p.x, y: p.y) }
      else { try session.swipe(from: (p.x, p.y), to: (r.x, r.y), milliseconds: 350) }
    }
  }
  @objc func up() { touch(from: CGPoint(x: 0.5, y: 0.32), to: CGPoint(x: 0.5, y: 0.71)) }
  @objc func down() { touch(from: CGPoint(x: 0.5, y: 0.71), to: CGPoint(x: 0.5, y: 0.32)) }
  @objc func enter() { send { try $0.type("\n") } }
  @objc func erase() { send { try $0.type("\u{8}") } }
  @objc func home() { send { try $0.press("home") } }
  func switcher() { send { try $0.press("appswitcher") } }
  func spotlight() { send { try $0.press("spotlight") } }
  func openApp(_ id: String) { send(recoverable: true) { try $0.activate(id) } }
  @objc func typeText() {
    let text = ui.input
    guard !text.isEmpty else { return }
    guard text.utf8.count <= 500, text.utf8.allSatisfy({ (32...126).contains($0) })
    else {
      ui.notify("Use up to 500 US keyboard characters.")
      return
    }
    guard canSend else { ui.notify("Wait for a live screen, then try again."); return }
    window.makeFirstResponder(nil)
    ui.input = ""
    send { try $0.type(text) }
  }
  @objc func cancel() { end("cancelled") }
  func windowWillClose(_ notification: Notification) { cancel() }
  func end(_ reason: String) {
    if ended { return }
    ended = true
    orientationPending = false
    if voice { freshness.pause() }
    ui.enabled = false
    ui.input = ""
    ui.message = ""
    onAnswer = nil
    feed.stop()
    feed.link.interrupt()
    window.orderOut(nil)
    surface.layer?.contents = nil
    surface.down = nil
    orientation = FrameOrientation()
    ui.coordinateEnabled = false
    onEnd?(reason)
  }
}
