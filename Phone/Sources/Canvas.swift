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
  var show: ((CGImage) -> Void)?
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
      } catch { stderrWrite("Stream unavailable. Trying still frames.\n") }
      if !ended {
        stderrWrite("Switching to still frames.\n")
        while !ended {
          do {
            let image = try link.look()
            guard image.way == nil || image.way == 1 else { break }
            DispatchQueue.main.async { if !self.ended { self.show?(image.image) } }
            Thread.sleep(forTimeInterval: 0.4)
          } catch { break }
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
    show?(cropped)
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
  let freshness = VoiceFreshness()
  var voiceState = "Connecting"
  var inputEnabled = false {
    didSet {
      surface.down = nil
      ui.enabled = inputEnabled && live && !ended
    }
  }
  let voice: Bool
  init(session: DeviceSession, request: String?, voice: Bool = false) {
    self.voice = voice
    feed = PhoneVideo(session)
    let area = NSScreen.main!.visibleFrame
    let h = area.height - 28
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
    surface.touch = { [weak self] a, b in
      self?.send { session in
        if hypot(a.x - b.x, a.y - b.y) < 0.016 {
          try session.tap(x: a.x, y: a.y)
        } else {
          try session.swipe(from: (a.x, a.y), to: (b.x, b.y), milliseconds: 350)
        }
      }
    }
    feed.show = { [weak self] image in self?.display(image) }
    feed.failed = { [weak self] in self?.end("stream lost") }
  }
  func start() {
    NSApp.setActivationPolicy(.regular)
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(nil)
    NSApp.activate(ignoringOtherApps: true)
    if !voice { feed.begin() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 24) { [weak self] in
      if let self, !self.live { self.end("no picture") }
    }
  }
  func display(_ image: CGImage) {
    if ended { return }
    guard image.width < image.height else {
      end("turn phone upright")
      return
    }
    if !live {
      let height = surface.frame.height
      let width = round(height * CGFloat(image.width) / CGFloat(image.height))
      window.setContentSize(NSSize(width: width + 308, height: height + 28))
      surface.frame.size.width = width
      window.center()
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
      ui.status = voice ? voiceState : "Connected"
      ui.counter = "Click to tap  ·  Drag to swipe"
      ui.enabled = !voice || inputEnabled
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
    !ended && live && pending < 10 && (!voice || (inputEnabled && freshness.canSend(at: now())))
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
  @objc func up() { send { try $0.swipe(from: (0.5, 0.32), to: (0.5, 0.71), milliseconds: 350) } }
  @objc func down() { send { try $0.swipe(from: (0.5, 0.71), to: (0.5, 0.32), milliseconds: 350) } }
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
    if voice { freshness.pause() }
    ui.enabled = false
    ui.input = ""
    ui.message = ""
    onAnswer = nil
    feed.stop()
    feed.link.interrupt()
    window.orderOut(nil)
    surface.layer?.contents = nil
    onEnd?(reason)
  }
}
