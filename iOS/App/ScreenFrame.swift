import CoreGraphics
import Foundation

/// Ignore blank transition frames. Never read labels or infer intent from pixels.
enum ScreenFrame {
    static func hasContrast(_ image: CGImage) -> Bool {
        guard image.height > image.width, image.width >= 200 else { return false }
        var values = [UInt8](repeating: 0, count: 40 * 80)
        return values.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 40, height: 80,
                                          bitsPerComponent: 8, bytesPerRow: 40,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: 40, height: 80))
            return Int(bytes.max() ?? 0) - Int(bytes.min() ?? 0) >= 20
        }
    }
}
