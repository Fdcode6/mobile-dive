import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Small comparisons and the picture itself, all without the graphics chip,
/// which iOS takes away from an app that isn't in front.
enum ScreenPatch {
    /// How different one spot is, from 0 to 255.
    static func change(_ old: CGImage, _ new: CGImage, x: Double, y: Double) -> Double? {
        guard let a = patch(old, x, y), let b = patch(new, x, y) else { return nil }
        return zip(a, b).reduce(0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(a.count)
    }
    private static func patch(_ image: CGImage, _ x: Double, _ y: Double) -> [UInt8]? {
        let w = Double(image.width), h = Double(image.height), across = w * 0.14, down = h * 0.05
        let box = CGRect(x: min(max(0, x * w - across / 2), w - across), y: min(max(0, y * h - down / 2), h - down), width: across, height: down)
        guard let part = image.cropping(to: box.integral) else { return nil }
        var values = [UInt8](repeating: 0, count: 16 * 12)
        let drawn = values.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 16,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            context.interpolationQuality = .low
            context.draw(part, in: CGRect(x: 0, y: 0, width: 16, height: 12))
            return true
        }
        return drawn ? values : nil
    }

    /// The screen in 48 by 96 grays, without the status bar.
    static func outline(_ image: CGImage) -> [UInt8] {
        let top = image.height * 7 / 100
        guard let part = image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: image.height - top)) else { return [] }
        var values = [UInt8](repeating: 0, count: 48 * 96)
        let drawn = values.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 48, height: 96, bitsPerComponent: 8, bytesPerRow: 48,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            context.interpolationQuality = .low
            context.draw(part, in: CGRect(x: 0, y: 0, width: 48, height: 96))
            return true
        }
        return drawn ? values : []
    }
    /// A blinking cursor is too small to count. A checkbox or a digit isn't.
    static func differs(_ old: [UInt8], _ new: [UInt8]) -> Bool {
        guard old.count == new.count else { return true }
        var cells = 0
        for (a, b) in zip(old, new) where abs(Int(a) - Int(b)) > 10 { cells += 1 }
        return cells >= 3
    }
    /// Only cancel an in-flight model request when a substantial part of the screen
    /// changed (app switch, scroll, new modal), not on subtle animations or cursors.
    static func majorChange(_ old: [UInt8], _ new: [UInt8]) -> Bool {
        guard old.count == new.count else { return true }
        var cells = 0
        for (a, b) in zip(old, new) where abs(Int(a) - Int(b)) > 20 { cells += 1 }
        return cells >= 180
    }

    static func photo(_ image: CGImage, tall: Int = 1024, quality: Double = 0.75) -> (data: Data, width: Int, height: Int)? {
        let ratio = min(1, Double(tall) / Double(max(image.width, image.height)))
        let width = Int(Double(image.width) * ratio), height = Int(Double(image.height) * ratio)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, small, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(target) ? (data as Data, width, height) : nil
    }
}
