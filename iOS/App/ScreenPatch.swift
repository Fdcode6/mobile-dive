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
    static func substantialScrollChange(_ old: [UInt8], _ new: [UInt8]) -> Bool {
        guard old.count == new.count, !old.isEmpty else { return false }
        var changes = 0
        for i in old.count / 6 ..< old.count * 5 / 6 where abs(Int(old[i]) - Int(new[i])) > 16 {
            changes += 1
            if changes >= 90 { return true }
        }
        return false
    }

    static func majorChange(_ old: [UInt8], _ new: [UInt8]) -> Bool {
        guard old.count == new.count else { return true }
        var cells = 0
        for (a, b) in zip(old, new) where abs(Int(a) - Int(b)) > 20 { cells += 1 }
        return cells >= 180
    }

    static func photo(_ image: CGImage, tall: Int = 1024, quality: Double = 0.75, mark: CGPoint? = nil) -> (data: Data, width: Int, height: Int)? {
        let ratio = min(1, Double(tall) / Double(max(image.width, image.height)))
        let width = Int(Double(image.width) * ratio), height = Int(Double(image.height) * ratio)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        if let mark {
            drawTapMarker(in: context, width: CGFloat(width), height: CGFloat(height), at: mark)
        }
        guard let small = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, small, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(target) ? (data as Data, width, height) : nil
    }

    /// 在归一化屏幕坐标（左上为原点）处绘制高对比度红圈十字准星，提示模型上一步点击未生效的实际落点。
    private static func drawTapMarker(in context: CGContext, width: CGFloat, height: CGFloat, at normalized: CGPoint) {
        let cx = min(max(normalized.x, 0), 1) * width
        // CGContext 坐标系左下为原点，需将屏幕顶部 y 翻转。
        let cy = (1 - min(max(normalized.y, 0), 1)) * height
        let radius = max(14, min(width, height) * 0.032)
        let tickInner = radius + 3
        let tickOuter = radius + max(7, radius * 0.45)

        context.saveGState()
        context.setShouldAntialias(true)

        // 1. 白色外描边（确保在深色/红色界面上同样清晰可见）
        context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.95)
        context.setLineWidth(5)
        context.strokeEllipse(in: CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2))

        // 2. 鲜红圆环 + 四向准星线
        context.setStrokeColor(red: 1, green: 0.16, blue: 0.16, alpha: 0.96)
        context.setLineWidth(2.8)
        context.strokeEllipse(in: CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2))

        let ticks: [(CGPoint, CGPoint)] = [
            (CGPoint(x: cx - tickOuter, y: cy), CGPoint(x: cx - tickInner, y: cy)),
            (CGPoint(x: cx + tickInner, y: cy), CGPoint(x: cx + tickOuter, y: cy)),
            (CGPoint(x: cx, y: cy - tickOuter), CGPoint(x: cx, y: cy - tickInner)),
            (CGPoint(x: cx, y: cy + tickInner), CGPoint(x: cx, y: cy + tickOuter)),
        ]
        for (a, b) in ticks {
            context.move(to: a)
            context.addLine(to: b)
        }
        context.strokePath()

        // 3. 中心小红点
        let dot: CGFloat = 3.5
        context.setFillColor(red: 1, green: 0.16, blue: 0.16, alpha: 0.96)
        context.fillEllipse(in: CGRect(x: cx - dot, y: cy - dot, width: dot * 2, height: dot * 2))
        context.restoreGState()
    }
}
