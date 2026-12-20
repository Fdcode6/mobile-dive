import CoreGraphics

// Rotation and corner mapping adapted from SPRTCS/mobile-dive PR #1 (Arman).
// SpringBoard reports 1 portrait, 2 upside down, and 3/4 landscape.
enum Turn {
  /// Quarter turns clockwise from native display pixels to the upright picture.
  static func quarters(_ way: UInt8, swapLandscape: Bool = false) -> Int {
    let swap = swapLandscape
    switch way {
    case 2: return 2
    case 3: return swap ? 1 : 3
    case 4: return swap ? 3 : 1
    default: return 0
    }
  }
  /// A point of the upright picture (fractions, origin top left) as the display holds it.
  static func native(_ p: CGPoint, quarters: Int) -> CGPoint {
    switch quarters {
    case 1: return CGPoint(x: p.y, y: 1 - p.x)
    case 2: return CGPoint(x: 1 - p.x, y: 1 - p.y)
    case 3: return CGPoint(x: 1 - p.y, y: p.x)
    default: return p
    }
  }
  static func upright(_ image: CGImage, quarters: Int) -> CGImage? {
    guard quarters != 0 else { return image }
    let w = image.width, h = image.height
    let (ow, oh) = quarters == 2 ? (w, h) : (h, w)
    let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
      ?? CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(
      data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0, space: space,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    ctx.interpolationQuality = .none
    switch quarters {
    case 1:
      ctx.translateBy(x: 0, y: CGFloat(oh))
      ctx.rotate(by: -.pi / 2)
    case 2:
      ctx.translateBy(x: CGFloat(ow), y: CGFloat(oh))
      ctx.rotate(by: .pi)
    default:
      ctx.translateBy(x: CGFloat(ow), y: 0)
      ctx.rotate(by: .pi / 2)
    }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage()
  }
}

/// PNG fallback images already follow the interface; stream frames use native display axes.
enum FrameSpace {
  case native
  case upright(UInt8?)
}

/// Keep the image and its inverse touch transform together. A later poll cannot retarget it.
struct FramePresentation {
  let image: CGImage
  let way: UInt8
  let quarters: Int?

  func native(_ point: CGPoint) -> CGPoint? {
    quarters.map { Turn.native(point, quarters: $0) }
  }
}

struct FrameOrientation {
  private var observed: UInt8 = 0
  private(set) var displayed: FramePresentation?

  mutating func observe(_ way: UInt8) {
    observed = (1...4).contains(way) ? way : 0
  }

  @discardableResult
  mutating func present(_ source: CGImage, space: FrameSpace = .native,
                        swapLandscape: Bool = false) -> CGImage? {
    let image: CGImage
    let way: UInt8
    let quarters: Int?
    switch space {
    case .native:
      way = observed
      let turn = Turn.quarters(way, swapLandscape: swapLandscape)
      guard let rotated = Turn.upright(source, quarters: turn) else { return nil }
      image = rotated
      quarters = turn
    case .upright(let answer):
      way = answer.flatMap { (1...4).contains($0) ? $0 : nil } ?? 0
      // Unknown upright PNGs must not inherit a previous picture's touch transform.
      image = source
      quarters = way == 0 ? nil : Turn.quarters(way, swapLandscape: swapLandscape)
      if way != 0 { observed = way }
    }
    displayed = FramePresentation(image: image, way: way, quarters: quarters)
    return image
  }
}
