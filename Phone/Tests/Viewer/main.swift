import AppKit
import CoreGraphics

// No pairing, Keychain, network, real phone, audio or installed companion is used.
let app = NSApplication.shared
func unconnectedSession() -> DeviceSession {
  DeviceSession(ip: "127.0.0.1", port: 1) {
    preconditionFailure("Viewer tests must never request a pairing or open a device")
  }
}
func drain(_ canvas: PhoneCanvas) {
  canvas.queue.sync {}
  RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
}
let session = unconnectedSession()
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

// A poll must defer to an already-started gesture, including a long drag with no queued send.
canvas.surface.down = point
precondition(!canvas.queryOrientation(read: { preconditionFailure("Poll interrupted a drag") }))
precondition(canvas.surface.down == point && !canvas.orientationPending)
canvas.surface.down = nil

// Real input admission paths must drop input during a slow poll, even beyond send's 3s expiry.
let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
let beforePoll = canvas.orientation.displayed!.native(point)
precondition(canvas.queryOrientation(read: {
  started.signal()
  precondition(release.wait(timeout: .now() + 10) == .success)
  return 4
}))
precondition(started.wait(timeout: .now() + 1) == .success)
precondition(canvas.orientationPending && !canvas.ui.enabled)
precondition(canvas.ui.status == "Checking orientation…")
precondition(!canvas.queryOrientation(read: { preconditionFailure("Overlapping poll") }))
canvas.feed.show?(portrait, .upright(1))
canvas.inputEnabled = true
precondition(!canvas.ui.enabled, "A frame or input-state update must not end the pause")
canvas.surface.touch?(point, point)
canvas.up()
canvas.down()
canvas.home()
canvas.enter()
canvas.erase()
canvas.switcher()
canvas.spotlight()
canvas.openApp("test.only")
canvas.ui.input = "test"
canvas.typeText()
canvas.send { _ in preconditionFailure("Input was retained behind a slow orientation query") }
precondition(canvas.pending == 0 && canvas.actions == 0)
RunLoop.current.run(until: Date(timeIntervalSinceNow: 3.2))
precondition(!canvas.ended && !canvas.feed.ended && canvas.pending == 0)
canvas.surface.down = point // Mouse-down during the pause must not survive its end.
release.signal()
drain(canvas)
precondition(!canvas.orientationPending && canvas.ui.enabled && canvas.ui.status == "Connected")
precondition(canvas.surface.down == nil && canvas.pending == 0 && canvas.actions == 0)
precondition(canvas.orientation.displayed!.native(point) == beforePoll,
  "Finishing the poll must not remap the visible frame")
canvas.send { _ in } // A newly accepted action can proceed without using a device.
drain(canvas)
precondition(canvas.actions == 1 && canvas.pending == 0 && !canvas.ended)
canvas.end("synthetic test completed")
precondition(canvas.ended && canvas.feed.ended)
precondition(canvas.orientation.displayed == nil && !canvas.ui.coordinateEnabled)

// The first picture can arrive during a poll; closing before it finishes must stay closed.
let opening = PhoneCanvas(session: unconnectedSession(), request: nil)
let openingStarted = DispatchSemaphore(value: 0), openingRelease = DispatchSemaphore(value: 0)
precondition(opening.queryOrientation(read: {
  openingStarted.signal()
  precondition(openingRelease.wait(timeout: .now() + 5) == .success)
  return 1
}, completion: { preconditionFailure("A closed viewer must not schedule another poll") }))
precondition(openingStarted.wait(timeout: .now() + 1) == .success)
opening.feed.show?(portrait, .native)
precondition(opening.live && !opening.ui.enabled && opening.ui.status == "Checking orientation…")
opening.send { _ in preconditionFailure("First-frame arrival ended the input pause") }
precondition(opening.pending == 0)
opening.end("closed during query")
openingRelease.signal()
drain(opening)
precondition(opening.ended && opening.feed.ended && !opening.ui.enabled && !opening.orientationPending)
precondition(opening.orientation.displayed == nil)

// A failed query must not unlock an upright PNG whose orientation is unknown.
let unknown = PhoneCanvas(session: unconnectedSession(), request: nil)
unknown.feed.show?(portrait, .upright(nil))
precondition(unknown.queryOrientation(read: { 0 }))
drain(unknown)
precondition(unknown.ui.enabled && !unknown.ui.coordinateEnabled)
unknown.surface.touch?(point, point)
precondition(unknown.pending == 0)
unknown.end("unknown frame test completed")

// Shared display changes must preserve voice portrait sizing, gestures and freshness gates.
let voice = PhoneCanvas(session: unconnectedSession(), request: nil, voice: true)
let voiceHeight = voice.surface.frame.height
precondition(!voice.queryOrientation(read: { preconditionFailure("Voice must never poll") }))
voice.observeOrientation(4)
voice.feed.show?(portrait, .upright(nil))
precondition(voice.live && !voice.ui.enabled && voice.ui.coordinateEnabled)
precondition(voice.surface.frame.height == voiceHeight)
precondition(voice.surface.frame.width == round(voiceHeight * 40 / 60))
precondition(voice.orientation.displayed!.native(point) == point)
voice.inputEnabled = true
voice.send { _ in preconditionFailure("Voice without fresh audio accepted input") }
precondition(voice.pending == 0)
voice.surface.down = point
voice.feed.show?(portrait, .native)
precondition(voice.surface.down == point, "A new voice frame must not cancel a gesture")
voice.freshness.heard(at: now())
voice.send { _ in }
drain(voice)
precondition(voice.actions == 1 && voice.pending == 0)
var voiceEnd = ""
voice.onEnd = { voiceEnd = $0 }
voice.feed.show?(expected, .native)
precondition(voice.ended && voiceEnd == "turn phone upright")
print("Viewer frame mapping, slow-query input pause, lifecycle and voice regressions passed")
