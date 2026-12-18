import AppKit

// Coordinates in Finder points, from bottom left. Include both pixel densities.
let orb = NSImage(contentsOfFile: CommandLine.arguments[1])!
let out = URL(fileURLWithPath: CommandLine.arguments[2])
func rgb(_ hex: Int, _ opacity: CGFloat = 1) -> NSColor {
  NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
          blue: CGFloat(hex & 255) / 255, alpha: opacity)
}
func line(_ text: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
  let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: size, weight: weight),
    .foregroundColor: color, .kern: -0.025 * size
  ]
  let value = NSAttributedString(string: text, attributes: attrs)
  value.draw(at: NSPoint(x: (640 - value.size().width) / 2, y: y - value.size().height / 2))
}
for scale in [1, 2] {
  let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1920 * scale,
    pixelsHigh: 1200 * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  bitmap.size = NSSize(width: 1920, height: 1200)
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  // Finder may open the volume in a larger existing tab. Keep the art anchored to the icons.
  NSGraphicsContext.current!.cgContext.translateBy(x: 0, y: 800)
  let frame = NSRect(x: 0, y: -800, width: 1920, height: 1200)
  rgb(0x080b13).setFill()
  frame.fill()
  func glow(_ point: CGPoint, _ radius: CGFloat, _ hex: Int, _ opacity: CGFloat) {
    NSGradient(starting: rgb(hex, opacity), ending: rgb(hex,0))!.draw(fromCenter: point, radius: 0,
      toCenter: point, radius: radius, options: [])
  }
  glow(CGPoint(x: 300,y: 435), 300, 0x304cc2, 0.39)
  glow(CGPoint(x: 0,y: 140), 240, 0x113979, 0.23)
  glow(CGPoint(x: 640,y: 130), 250, 0x3545ae, 0.18)
  orb.draw(in: NSRect(x: 278, y: 299, width: 84, height: 84))
  line("Mobile Dive", y: 279, size: 33, weight: .semibold, color: .white)
  line("Drag Mobile Dive to Applications", y: 241, size: 17, weight: .regular, color: rgb(0xc1cfea))
  // Finder renders the filename in black over image backgrounds.
  for x in [170, 470] {
    rgb(0xc4ddff).setFill()
    NSBezierPath(roundedRect: NSRect(x: x - 72, y: 46, width: 144, height: 30),
                 xRadius: 15, yRadius: 15).fill()
  }
  let arrow = NSBezierPath()
  arrow.lineWidth = 3.5
  arrow.lineCapStyle = .round
  arrow.lineJoinStyle = .round
  arrow.move(to: CGPoint(x: 295, y: 137))
  arrow.line(to: CGPoint(x: 345, y: 137))
  arrow.move(to: CGPoint(x: 331, y: 151))
  arrow.line(to: CGPoint(x: 345, y: 137))
  arrow.line(to: CGPoint(x: 331, y: 123))
  rgb(0x8accff).setStroke()
  arrow.stroke()
  NSGraphicsContext.restoreGraphicsState()
  let name = scale == 1 ? "Dive.png" : "Dive@2x.png"
  try bitmap.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
}
