import AppKit

/// The challenge exists only on the screen. No reply field or app activation.
final class DemoCard {
  let expected: String
  private let card: NSPanel
  init() {
    let a = Int.random(in: 12...59)
    let b = Int.random(in: 11...19)
    expected = String(a * b)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    card = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 138),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    card.title = "Skydive Check"
    card.level = .floating
    card.hidesOnDeactivate = false
    card.isReleasedWhenClosed = false
    card.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces, .ignoresCycle]
    card.isOpaque = false
    card.backgroundColor = .clear
    card.hasShadow = true
    let surface = NSVisualEffectView(frame: card.contentView!.bounds)
    surface.material = .popover
    surface.state = .active
    surface.wantsLayer = true
    surface.layer?.cornerCurve = .continuous
    surface.layer?.cornerRadius = 24
    surface.layer?.masksToBounds = true
    card.contentView = surface
    let title = NSTextField(labelWithString: card.title)
    title.font = .systemFont(ofSize: 16, weight: .semibold)
    title.textColor = .secondaryLabelColor
    title.frame = NSRect(x: 0, y: 93, width: 300, height: 22)
    title.alignment = .center
    surface.addSubview(title)
    let question = NSTextField(labelWithString: "\(a) × \(b)")
    question.font = .monospacedDigitSystemFont(ofSize: 44, weight: .bold)
    question.frame = NSRect(x: 0, y: 21, width: 300, height: 56)
    question.alignment = .center
    surface.addSubview(question)
    if console.timing { console.note("Demo used \(a) × \(b)") }
  }

  func show() {
    card.center()
    card.orderFrontRegardless()
    card.displayIfNeeded()
  }
  func hide() { card.orderOut(nil) }
}
