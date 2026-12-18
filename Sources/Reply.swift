import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - Reply panel

final class ReplyWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}
final class Hint: NSTextField {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
final class ReplyText: NSTextView {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}

final class Receiver: NSObject, NSWindowDelegate, NSTextViewDelegate {
  let demo: Bool
  let a = Int.random(in: 12...59), b = Int.random(in: 11...19)
  let window = ReplyWindow(
    contentRect: NSRect(x: 0, y: 0, width: 408, height: 106), styleMask: [.borderless],
    backing: .buffered, defer: false)
  let box = NSView()
  let editor = ReplyText(frame: .zero)
  let scroll = NSScrollView()
  let hint = Hint(labelWithString: "Type your answer")
  let send = NSButton()
  var result: String?
  var cancelled = false
  var shown = false
  var armed = false
  var expected: String { String(a * b) }

  init(demo: Bool) {
    self.demo = demo
    super.init()
    window.isReleasedWhenClosed = false
    window.title = "Skydive Result"
    window.setAccessibilityTitle("Skydive Result")
    window.delegate = self
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    window.backgroundColor = .clear
    window.isOpaque = false
    window.hasShadow = true
    window.isMovableByWindowBackground = true
    let root = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 408, height: 106))
    root.material = .popover
    root.blendingMode = .behindWindow
    root.state = .active
    root.wantsLayer = true
    root.layer?.cornerCurve = .continuous
    root.layer?.cornerRadius = 21
    root.layer?.masksToBounds = true
    root.layer?.borderWidth = 0.75
    root.autoresizingMask = [.width, .height]
    window.contentView = root
    let symbol = NSImageView(frame: NSRect(x: 17, y: 70, width: 21, height: 23))
    symbol.image = NSImage(systemSymbolName: "terminal.fill", accessibilityDescription: nil)
    symbol.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
    symbol.contentTintColor = .secondaryLabelColor
    symbol.autoresizingMask = .minYMargin
    root.addSubview(symbol)
    let title = NSTextField(labelWithString: "Skydive Result")
    title.frame = NSRect(x: 45, y: 71, width: 155, height: 20)
    title.font = .systemFont(ofSize: 14, weight: .semibold)
    title.autoresizingMask = .minYMargin
    root.addSubview(title)
    if demo {
      let sum = NSTextField(labelWithString: "\(a) × \(b)")
      sum.font = .monospacedDigitSystemFont(ofSize: 19, weight: .semibold)
      sum.frame = NSRect(x: 215, y: 69, width: 137, height: 25)
      sum.alignment = .right
      sum.autoresizingMask = .minYMargin
      root.addSubview(sum)
    }
    let close = NSButton(frame: NSRect(x: 364, y: 67, width: 30, height: 30))
    close.isBordered = false
    close.image = NSImage(
      systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel task")
    close.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
    close.contentTintColor = .secondaryLabelColor
    close.setAccessibilityLabel("Cancel task")
    close.toolTip = "Cancel task (Esc)"
    close.target = self
    close.action = #selector(cancel)
    close.autoresizingMask = .minYMargin
    root.addSubview(close)

    box.frame = NSRect(x: 11, y: 11, width: 386, height: 50)
    box.autoresizingMask = .height
    box.wantsLayer = true
    box.layer?.cornerCurve = .continuous
    box.layer?.cornerRadius = 13
    box.layer?.borderWidth = 1
    root.addSubview(box)
    scroll.frame = NSRect(x: 13, y: 13, width: 322, height: 24)
    scroll.drawsBackground = false
    scroll.autoresizingMask = [.height, .width]
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.autohidesScrollers = true
    editor.frame = NSRect(x: 0, y: 0, width: 322, height: 24)
    editor.minSize = NSSize(width: 0, height: 24)
    editor.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    editor.isVerticallyResizable = true
    editor.isHorizontallyResizable = false
    editor.autoresizingMask = [.width]
    editor.textContainer?.widthTracksTextView = true
    editor.textContainer?.lineFragmentPadding = 0
    editor.textContainerInset = NSSize(width: 0, height: 2)
    editor.font = .systemFont(ofSize: 16)
    editor.drawsBackground = false
    editor.isRichText = false
    editor.importsGraphics = false
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.isAutomaticTextReplacementEnabled = false
    editor.isContinuousSpellCheckingEnabled = false
    editor.setAccessibilityLabel("Result")
    editor.delegate = self
    scroll.documentView = editor
    box.addSubview(scroll)
    hint.frame = NSRect(x: 11, y: 14, width: 300, height: 22)
    hint.font = .systemFont(ofSize: 16)
    hint.textColor = .secondaryLabelColor
    hint.autoresizingMask = .minYMargin
    box.addSubview(hint)
    send.frame = NSRect(x: 342, y: 7, width: 36, height: 36)
    send.isBordered = false
    send.image = NSImage(
      systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: "Submit")
    send.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 25, weight: .semibold)
    send.contentTintColor = .controlAccentColor
    send.setAccessibilityLabel("Submit")
    send.toolTip = "Submit (Return)"
    send.target = self
    send.action = #selector(submit)
    box.addSubview(send)
    window.initialFirstResponder = editor
    style()
  }
  func style() {
    window.effectiveAppearance.performAsCurrentDrawingAppearance {
      window.contentView?.layer?.borderColor = NSColor.separatorColor.cgColor
      box.layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.86).cgColor
      box.layer?.borderColor =
        (window.isKeyWindow
        ? NSColor.controlAccentColor.withAlphaComponent(0.72) : NSColor.separatorColor).cgColor
    }
  }
  func windowDidBecomeKey(_ notification: Notification) { style() }
  func windowDidResignKey(_ notification: Notification) { style() }
  func show(focus: Bool) {
    if !shown {
      let screen =
        NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
        ?? NSScreen.main
      if let rect = screen?.visibleFrame {
        let x = demo ? rect.midX - window.frame.width / 2 : rect.maxX - window.frame.width - 24
        let y = demo ? rect.midY - window.frame.height / 2 : rect.minY + 24
        window.setFrameOrigin(NSPoint(x: max(rect.minX, x), y: y))
      }
      shown = true
    }
    window.orderFrontRegardless()
    if focus {
      NSApp.activate(ignoringOtherApps: true)
      window.makeKeyAndOrderFront(nil)
      window.makeFirstResponder(editor)
    }
    style()
  }
  func textDidChange(_ notification: Notification) {
    hint.isHidden = !editor.string.isEmpty
    guard let lm = editor.layoutManager, let tc = editor.textContainer else { return }
    lm.ensureLayout(for: tc)
    let height = 106 + min(156, max(0, ceil(lm.usedRect(for: tc).height) - 20))
    if abs(height - window.frame.height) > 0.5 {
      var rect = window.frame
      rect.size.height = height
      if let screen = window.screen {
        rect.origin.y = min(rect.minY, screen.visibleFrame.maxY - height)
      }
      window.setFrame(rect, display: true)
      editor.scrollRangeToVisible(editor.selectedRange())
    }
  }
  func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.cancelOperation(_:)) {
      cancel()
      return true
    }
    if selector == #selector(NSResponder.insertNewline(_:)) {
      if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
        textView.insertNewlineIgnoringFieldEditor(nil)
      } else {
        submit()
      }
      return true
    }
    return false
  }
  @objc func submit() {
    guard armed, result == nil else { return }
    let s = clean(editor.string)
    if !s.isEmpty { result = s }
  }
  @objc func cancel() { cancelled = true }
  func windowWillClose(_ notification: Notification) { cancelled = true }
}

// Only a single registered shortcut, never a global keyboard monitor.
final class ReplyShortcut {
  var registration: EventHotKeyRef?
  var handler: EventHandlerRef?
  let receiver: Receiver
  init(_ target: Receiver) { receiver = target }
  func register() -> Bool {
    var type = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, context in
        var id = EventHotKeyID()
        guard let event, let context,
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
          id.signature == 0x5344_4956, id.id == 1
        else { return OSStatus(eventNotHandledErr) }
        let receiver = Unmanaged<Receiver>.fromOpaque(context).takeUnretainedValue()
        if receiver.armed {
          DispatchQueue.main.async {
            guard receiver.armed else { return }
            console.stage("Reply opened", live: "Receiving reply")
            receiver.show(focus: true)
          }
        }
        return noErr
      }, 1, &type, Unmanaged.passUnretained(receiver).toOpaque(), &handler)
    guard status == noErr else { return false }
    let err = RegisterEventHotKey(
      UInt32(kVK_ANSI_J), UInt32(controlKey | optionKey | cmdKey),
      EventHotKeyID(signature: 0x5344_4956, id: 1), GetApplicationEventTarget(),
      UInt32(kEventHotKeyExclusive), &registration)
    return err == noErr
  }
  func release() {
    if let registration {
      UnregisterEventHotKey(registration)
      self.registration = nil
    }
    if let handler {
      RemoveEventHandler(handler)
      self.handler = nil
    }
  }
  deinit { release() }
}
