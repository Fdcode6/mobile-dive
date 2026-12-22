// Adapted for foreground web view sessions from JuanQuenga/skydive-ios,
// commit 10456012c84261a648005dc594c07bde4c5a5370 (Apache-2.0).
// Copyright 2026 Raynan Wuyep and cell-use contributors.
// Compare the entire browser viewport, including the first row.
import CoreGraphics
import CoreVideo
import Foundation

// The worker writes a pooled buffer once. From then on the app only reads it.
struct PreparedScreen: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let duplicate: Bool
    var moving = false
}

actor SkydiveRenderer {
    private var pool: CVPixelBufferPool?
    private var previous: CVPixelBuffer?
    private var previousTime = Date.distantPast
    private let width: Int
    private let height: Int

    init(width:Int,height:Int) {
        self.width = width
        self.height = height
    }

    func prepare(_ image:CGImage, time:Date, compareWith:Date?, scrollEnded:Date? = nil) -> PreparedScreen? {
        guard !Task.isCancelled else { return nil }
        if pool == nil {
            let format: [CFString:Any] = [
                kCVPixelBufferIOSurfacePropertiesKey:[:] as CFDictionary,
                kCVPixelBufferWidthKey:width, kCVPixelBufferHeightKey:height,
                kCVPixelBufferPixelFormatTypeKey:kCVPixelFormatType_32BGRA,
                kCVPixelBufferCGImageCompatibilityKey:true,
                kCVPixelBufferCGBitmapContextCompatibilityKey:true
            ]
            guard CVPixelBufferPoolCreate(nil,nil,format as CFDictionary,&pool) == kCVReturnSuccess else { return nil }
        }
        var output: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil,pool,&output) == kCVReturnSuccess,
              let pixel = output, CVPixelBufferLockBaseAddress(pixel,[]) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixel,[]) }
        let stride = CVPixelBufferGetBytesPerRow(pixel)
        guard let base = CVPixelBufferGetBaseAddress(pixel),
              let context = CGContext(data:base,width:width,height:height,bitsPerComponent:8,bytesPerRow:stride,
                space:CGColorSpaceCreateDeviceRGB(),
                bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = abs(image.width-width)<=1 && abs(image.height-height)<=1 ? .none:.high
        let whole = CGRect(x:0,y:0,width:width,height:height)
        let area = ScreenFit.area(of:CGSize(width:image.width,height:image.height),in:whole.size)
        if area.width < 1 || area.height < 1 {
            // The other screen of a phone that was folded since the call began.
            context.setFillColor(CGColor(red:0,green:0,blue:0,alpha:1))
            context.fill(whole)
        }
        context.draw(image,in:CGRect(x:area.minX*whole.width,y:(1-area.maxY)*whole.height,
                                     width:area.width*whole.width,height:area.height*whole.height))
        context.flush()
        // Compare two distinct post-action captures. A short minimum gap
        // avoids treating a burst of identical decoder output as settled.
        if let lift = scrollEnded, time.timeIntervalSince(lift) < 2 {
            let spacing = 0.12
            if previousTime > lift, time.timeIntervalSince(previousTime) < spacing {
                return PreparedScreen(buffer:pixel,duplicate:false,moving:true)
            }
            var moving = true
            if previousTime > lift, let previous, CVPixelBufferGetBytesPerRow(previous) == stride,
               CVPixelBufferLockBaseAddress(previous,.readOnly) == kCVReturnSuccess {
                defer { CVPixelBufferUnlockBaseAddress(previous,.readOnly) }
                if let last = CVPixelBufferGetBaseAddress(previous) {
                    var changed = 0
                    var samples = 0
                    var firstChanged = height
                    var lastChanged = -1
                    let inset = height/6
                    for y in Swift.stride(from:inset,to:height-inset/2,by:max(1,height/160)) {
                        let before = changed
                        for x in Swift.stride(from:width/32,to:width-width/32,by:max(1,width/96)) {
                            let offset = y * stride + x * 4
                            for channel in 0..<3 {
                                let a = Int(base.load(fromByteOffset:offset+channel,as:UInt8.self))
                                let b = Int(last.load(fromByteOffset:offset+channel,as:UInt8.self))
                                if abs(a-b) > 24 { changed += 1; break }
                            }
                            samples += 1
                        }
                        // Ignore isolated pixels when measuring how far changes span.
                        if changed - before >= 2 {
                            firstChanged = min(firstChanged,y)
                            lastChanged = y
                        }
                    }
                    // A fading control can keep changing after list rows stop.
                    // Give it an extra capture, then tolerate only a small patch
                    // confined to one short strip. Hold distributed row shifts.
                    let localized = time.timeIntervalSince(lift) >= 0.4 &&
                        lastChanged - firstChanged < height/9 && changed * 100 <= samples * 4
                    moving = changed * 100 > samples && !localized
                }
            }
            previous = pixel
            previousTime = time
            return PreparedScreen(buffer:pixel,duplicate:false,moving:moving)
        }
        if compareWith == previousTime, let previous, CVPixelBufferGetBytesPerRow(previous) == stride,
           CVPixelBufferLockBaseAddress(previous,.readOnly) == kCVReturnSuccess {
            defer { CVPixelBufferUnlockBaseAddress(previous,.readOnly) }
            if let last = CVPixelBufferGetBaseAddress(previous) {
                // Byte alignment padding isn't part of the rendered page.
                let equal = stride == width*4
                    ? memcmp(base,last,stride*height)==0
                    : (0..<height).allSatisfy { row in
                        memcmp(base.advanced(by:row*stride),last.advanced(by:row*stride),width*4)==0
                    }
                if equal {return PreparedScreen(buffer:pixel,duplicate:true)}
            }
        }
        previous = pixel
        previousTime = time
        return PreparedScreen(buffer:pixel,duplicate:false)
    }
}
