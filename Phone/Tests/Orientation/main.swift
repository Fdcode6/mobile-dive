import CoreGraphics
import Foundation

// Synthetic pixels only: no device, network, capture session or user preferences.
// The colored-corner fixture adapts the landscape tests contributed in PR #1.
func fixture(width: Int = 4, height: Int = 6) -> CGImage {
  var pixels = [UInt8](repeating: 0, count: width * height * 4)
  let corners = [(0, 0, [255, 0, 0]), (width - 1, 0, [0, 255, 0]),
                 (0, height - 1, [0, 0, 255]), (width - 1, height - 1, [255, 255, 255])]
  for (x, y, color) in corners {
    for channel in 0..<3 { pixels[(y * width + x) * 4 + channel] = UInt8(color[channel]) }
  }
  return pixels.withUnsafeMutableBytes { bytes in
    CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
              bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
  }
}

func pixels(_ image: CGImage) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
  bytes.withUnsafeMutableBytes { buffer in
    let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                            bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  }
  // Skip the unused fourth byte so comparisons only cover rendered color.
  return stride(from: 0, to: bytes.count, by: 4).flatMap { Array(bytes[$0..<$0 + 3]) }
}

func corner(_ image: CGImage, _ x: Int, _ y: Int) -> String {
  let rgb = pixels(image), offset = (y * image.width + x) * 3
  switch (rgb[offset] > 128, rgb[offset + 1] > 128, rgb[offset + 2] > 128) {
  case (true, false, false): return "TL"
  case (false, true, false): return "TR"
  case (false, false, true): return "BL"
  case (true, true, true): return "BR"
  default: return "--"
  }
}

func sameImage(_ lhs: CGImage, _ rhs: CGImage) {
  precondition(lhs.width == rhs.width && lhs.height == rhs.height)
  precondition(pixels(lhs) == pixels(rhs), "The source image must remain unchanged")
}

func samePoint(_ lhs: CGPoint?, _ rhs: CGPoint) {
  guard let lhs else { preconditionFailure("Expected a coordinate mapping") }
  precondition(abs(lhs.x - rhs.x) < 0.000001 && abs(lhs.y - rhs.y) < 0.000001,
               "Coordinate mapping disagrees: \(lhs) vs \(rhs)")
}

func cornersAgree(_ image: CGImage, map: (CGPoint) -> CGPoint?) {
  for (x, y) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
    let color = corner(image, x * (image.width - 1), y * (image.height - 1))
    guard let native = map(CGPoint(x: x, y: y)) else {
      preconditionFailure("Expected a mapping for a known frame")
    }
    let expected = (native.y < 0.5 ? "T" : "B") + (native.x < 0.5 ? "L" : "R")
    precondition(color == expected, "Displayed corner \(color) maps to \(expected)")
  }
}

let portrait = fixture()
let wide = fixture(width: 6, height: 4)
let point = CGPoint(x: 0.2, y: 0.7)
let expectedPoints = [point, CGPoint(x: 0.7, y: 0.8), CGPoint(x: 0.8, y: 0.3),
                      CGPoint(x: 0.3, y: 0.2)]
for source in [portrait, wide] {
  for quarters in 0...3 {
    let image = Turn.upright(source, quarters: quarters)!
    precondition(image.width == (quarters.isMultiple(of: 2) ? source.width : source.height))
    precondition(image.height == (quarters.isMultiple(of: 2) ? source.height : source.width))
    cornersAgree(image) { Turn.native($0, quarters: quarters) }
    samePoint(Turn.native(point, quarters: quarters), expectedPoints[quarters])
  }
}
precondition(corner(Turn.upright(portrait, quarters: 1)!, 5, 0) == "TL",
             "A clockwise turn moves top left to top right")
precondition(Turn.quarters(1) == 0 && Turn.quarters(2) == 2)
precondition(Turn.quarters(3) == 3 && Turn.quarters(4) == 1)
precondition(Turn.quarters(3, swapLandscape: true) == 1)
precondition(Turn.quarters(4, swapLandscape: true) == 3)
for invalid: UInt8 in [0, 5, 255] { precondition(Turn.quarters(invalid) == 0) }
print("Portrait and wide images agree with coordinate mapping for all four turns")

for source in [portrait, wide] {
  var initial = FrameOrientation()
  sameImage(initial.present(source)!, source)
  precondition(initial.displayed?.way == 0 && initial.displayed?.quarters == 0)
  samePoint(initial.displayed?.native(point), point)
}
print("The first native frame remains visible and actionable before orientation is known")

var polled = FrameOrientation()
polled.observe(3)
let shown = polled.present(portrait)!
let captured = polled.displayed!
precondition(captured.way == 3 && captured.quarters == 3)
cornersAgree(shown, map: captured.native)
for observation: UInt8 in [4, 2, 0, 255] {
  polled.observe(observation)
  precondition(polled.displayed?.way == 3 && polled.displayed?.quarters == 3)
  sameImage(polled.displayed!.image, shown)
  samePoint(polled.displayed?.native(point), expectedPoints[3])
}
polled.observe(4)
let next = polled.present(portrait)!
precondition(polled.displayed?.way == 4 && polled.displayed?.quarters == 1)
cornersAgree(next, map: polled.displayed!.native)
samePoint(captured.native(point), expectedPoints[3])
print("Orientation polling cannot change the last displayed frame or its captured mapping")

for invalid: UInt8 in [0, 5, 255] {
  var state = FrameOrientation()
  state.observe(4)
  _ = state.present(portrait)
  state.observe(invalid)
  sameImage(state.present(portrait)!, portrait)
  precondition(state.displayed?.way == 0 && state.displayed?.quarters == 0)
  samePoint(state.displayed?.native(point), point)
}
print("Unknown or invalid polls clear the observation for the next native frame")

for way: UInt8 in 1...4 {
  let quarters = Turn.quarters(way)
  let upright = Turn.upright(portrait, quarters: quarters)!
  var state = FrameOrientation()
  sameImage(state.present(upright, space: .upright(way))!, upright)
  precondition(state.displayed?.way == way && state.displayed?.quarters == quarters)
  cornersAgree(state.displayed!.image, map: state.displayed!.native)
  // A known PNG also supplies orientation for the next native stream frame.
  sameImage(state.present(portrait)!, upright)
  precondition(state.displayed?.quarters == quarters)
}
print("Known upright stills are not rotated twice and retain their native-coordinate mapping")

for unknown: UInt8? in [nil, 0, 5, 255] {
  var state = FrameOrientation()
  state.observe(4)
  _ = state.present(portrait)
  sameImage(state.present(wide, space: .upright(unknown))!, wide)
  precondition(state.displayed?.quarters == nil)
  precondition(state.displayed?.native(point) == nil,
               "An unknown upright still must not reuse a previous coordinate mapping")
  state.observe(3)
  sameImage(state.displayed!.image, wide)
  precondition(state.displayed?.native(point) == nil,
               "A later poll cannot assign a mapping to an already displayed unknown still")
}
print("Unknown upright stills remain visible while coordinate input stays unavailable")

var swapped = FrameOrientation()
swapped.observe(3)
_ = swapped.present(portrait, swapLandscape: false)
let beforeSwap = swapped.displayed!
samePoint(beforeSwap.native(point), expectedPoints[3])
_ = swapped.present(portrait, swapLandscape: true)
precondition(swapped.displayed?.quarters == 1)
cornersAgree(swapped.displayed!.image, map: swapped.displayed!.native)
samePoint(swapped.displayed?.native(point), expectedPoints[1])
samePoint(beforeSwap.native(point), expectedPoints[3])
for way: UInt8 in [1, 2] {
  precondition(Turn.quarters(way, swapLandscape: true) == Turn.quarters(way))
}
print("Landscape preferences apply to the next presentation without changing an older snapshot")
