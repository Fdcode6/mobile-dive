import AppKit
import CoreGraphics

// No pairing, Keychain, network, real phone, audio or installed companion is used.
let app = NSApplication.shared
let session = DeviceSession(ip: "127.0.0.1", port: 1) {
  preconditionFailure("Viewer tests must never request a pairing or open a device")
}
precondition(session.viewerOrientation() == 0, "An idle query must not connect")
let pixels = CGContext(data: nil, width: 40, height: 60, bitsPerComponent: 8,
  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
pixels.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.9, alpha: 1))
pixels.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
let portrait = pixels.makeImage()!
let canvas = PhoneCanvas(session: session, request: nil)
// Directly deliver the same feed callback used by the manual viewer; never start capture.
canvas.feed.show?(portrait, .native)
precondition(canvas.live && canvas.frames == 1 && !canvas.ended)
precondition(canvas.surface.frame.height > canvas.surface.frame.width)
let point = CGPoint(x: 0.2, y: 0.7)
let old = canvas.orientation.displayed!.native(point)
canvas.surface.down = point
canvas.observeOrientation(4)
precondition(canvas.orientation.displayed!.native(point) == old,
  "A poll must not remap the frame still visible to the user")
precondition(canvas.surface.down == point, "A poll alone must not alter a pending gesture")
canvas.feed.show?(portrait, .native)
precondition(canvas.surface.down == nil, "Changed picture orientation must cancel a drag")
precondition(canvas.surface.frame.width > canvas.surface.frame.height)
let expected = canvas.orientation.displayed!.image
precondition(expected.width == 60 && expected.height == 40)
let area = canvas.window.screen!.visibleFrame
precondition(canvas.window.frame.width <= area.width)
precondition(canvas.ui.coordinateEnabled && canvas.way == 4)
// A 180-degree mapping change keeps the same dimensions but must still cancel the drag.
canvas.surface.down = point
canvas.observeOrientation(3)
canvas.feed.show?(portrait, .native)
precondition(canvas.surface.down == nil)
// Upright PNGs are neither rotated again nor mapped through stale poll results.
canvas.feed.show?(expected, .upright(nil))
precondition(canvas.orientation.displayed!.image === expected)
precondition(!canvas.ui.coordinateEnabled && canvas.way == 0)
canvas.surface.touch?(point, point)
canvas.up()
canvas.down()
precondition(canvas.pending == 0, "Unknown PNGs must block all coordinate controls")
canvas.observeOrientation(1)
precondition(!canvas.ui.coordinateEnabled, "A later poll cannot identify a previous PNG")
canvas.feed.show?(portrait, .upright(1))
precondition(canvas.ui.coordinateEnabled && canvas.way == 1)
precondition(canvas.surface.frame.height > canvas.surface.frame.width)
canvas.end("synthetic test completed")
precondition(canvas.ended && canvas.feed.ended)
precondition(canvas.orientation.displayed == nil && !canvas.ui.coordinateEnabled)
print("Manual viewer feed, resizing, poll stability, drag cancellation and unknown-PNG input gates passed")
