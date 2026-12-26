import CoreGraphics
import CoreText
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

    struct StepChangeAssessment: Equatable, Sendable {
        /// 全局结构 + 点击落点局部像素综合判定：本步操作是否产生了真实界面响应。
        let effectiveChanged: Bool
        /// 是否发生了跨页跳转、弹窗开关或大幅滚动级别的全局变化。
        let majorChanged: Bool
        /// 48×96 网格中显著变化的格子数（已屏蔽系统状态栏与折叠屏灵动岛读秒区）。
        let changedCells: Int
        /// 若本步含具体点击坐标，落点周围局部区域的平均像素变化量（0...255）。
        let localTapDelta: Double?

        /// 点击落点周围像素是否纹丝未动（用于识别页面别处有轮播/动效、但手指实际点在死区的情况）。
        var tapSiteStatic: Bool {
            guard let localTapDelta else { return false }
            return localTapDelta < 3.2
        }
    }

    /// The screen in 48 by 96 grays, without the status bar (and without the unfolded foldable right-side Dynamic Island / clock rail).
    static func outline(_ image: CGImage, folds: Bool = false) -> [UInt8] {
        let top = image.height * 7 / 100
        guard image.height > top,
              let part = image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: image.height - top)) else { return [] }
        var values = [UInt8](repeating: 0, count: 48 * 96)
        let drawn = values.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 48, height: 96, bitsPerComponent: 8, bytesPerRow: 48,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            context.interpolationQuality = .low
            context.draw(part, in: CGRect(x: 0, y: 0, width: 48, height: 96))
            return true
        }
        guard drawn else { return [] }
        // 折叠屏展开态（近方屏或横屏，宽高比 >= 0.62）：右侧竖栏顶部（x >= 0.84, y <= 0.38）为系统灵动岛读秒计时器、系统时钟与电量环，每秒跳字必须屏蔽。
        let aspect = Double(image.width) / Double(max(1, image.height))
        if folds && aspect >= 0.62 {
            for row in 0..<96 {
                let normY = 0.07 + 0.93 * (Double(row) + 0.5) / 96.0
                guard normY <= 0.38 else { break }
                for col in 0..<48 {
                    let normX = (Double(col) + 0.5) / 48.0
                    if normX >= 0.84 {
                        values[row * 48 + col] = 0
                    }
                }
            }
        }
        return values
    }

    static func countChangedCells(_ old: [UInt8], _ new: [UInt8], delta: Int = 14) -> Int {
        guard !old.isEmpty, old.count == new.count else { return 0 }
        var cells = 0
        for (a, b) in zip(old, new) where abs(Int(a) - Int(b)) > delta { cells += 1 }
        return cells
    }

    /// 统计 48×96 轮廓网格中变化像素的总格数以及跨越的列数与行数（纯位运算，零堆分配）。
    static func changeDistribution(_ old: [UInt8], _ new: [UInt8], delta: Int = 14) -> (cells: Int, cols: Int, rows: Int) {
        guard !old.isEmpty, old.count == new.count else { return (0, 0, 0) }
        let gridCols = 48
        var cells = 0
        var colMask: UInt64 = 0
        var rowLo: UInt64 = 0
        var rowHi: UInt64 = 0
        for idx in 0..<old.count where abs(Int(old[idx]) - Int(new[idx])) > delta {
            cells += 1
            let col = idx % gridCols
            let row = idx / gridCols
            colMask |= (1 &<< UInt64(col))
            if row < 64 {
                rowLo |= (1 &<< UInt64(row))
            } else if row < 128 {
                rowHi |= (1 &<< UInt64(row - 64))
            }
        }
        return (cells, colMask.nonzeroBitCount, rowLo.nonzeroBitCount + rowHi.nonzeroBitCount)
    }

    /// 过滤光标闪烁、角标呼吸与编码噪点：需至少 8 个网格单元（约 0.17% 画面）发生 >14 灰度变化才算画面变动。
    static func differs(_ old: [UInt8], _ new: [UInt8]) -> Bool {
        guard old.count == new.count else { return true }
        return countChangedCells(old, new, delta: 14) >= 8
    }

    /// 用于 `settle` 画面静止检测的二维分布变化判定：要求变化像素同时跨越至少 6 列 × 7 行（或大面积条幅 >= 48 格），
    /// 彻底忽略局部小 GIF 动图、加载小转圈或直播角标闪烁，避免无谓拖慢抓图等待。
    static func motionDiffers(_ old: [UInt8], _ new: [UInt8]) -> Bool {
        guard old.count == new.count else { return true }
        let dist = changeDistribution(old, new, delta: 16)
        if dist.cells >= 48 { return true }
        return dist.cells >= 16 && dist.cols >= 6 && dist.rows >= 7
    }

    /// 综合全局结构变化与点击落点周围局部像素变化，像人眼一样判断上一步操作是否真正生效。
    static func assessStepChange(
        actionName: String,
        beforeImage: CGImage?,
        afterImage: CGImage?,
        beforeOutline: [UInt8],
        afterOutline: [UInt8],
        tapPoint: CGPoint? = nil
    ) -> StepChangeAssessment {
        let cells = countChangedCells(beforeOutline, afterOutline, delta: 14)
        let major = !beforeOutline.isEmpty && !afterOutline.isEmpty && majorChange(beforeOutline, afterOutline)
        var localDelta: Double? = nil
        if let tap = tapPoint, let beforeImage, let afterImage {
            localDelta = change(beforeImage, afterImage, x: tap.x, y: tap.y)
        }
        let effective: Bool
        if major || cells >= 24 {
            effective = true
        } else if (actionName == "tap" || actionName == "long_press"), let delta = localDelta {
            // 既能捕捉仅占 2~4 格的小复选框/小开关勾选或局部弹出气泡（delta >= 3.5），又能拦截全局微噪 + 落点死区（cells < 8 && delta < 3.5）
            effective = delta >= 3.5 || cells >= 8
        } else {
            effective = cells >= 8
        }
        return StepChangeAssessment(
            effectiveChanged: effective,
            majorChanged: major,
            changedCells: cells,
            localTapDelta: localDelta
        )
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

    static func photo(_ image: CGImage, tall: Int = 1024, quality: Double = 0.78, mark: CGPoint? = nil) -> (data: Data, width: Int, height: Int)? {
        let ratio = min(1, Double(tall) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * ratio).rounded()))
        let height = max(1, Int((Double(image.height) * ratio).rounded()))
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

    struct ZoomCropResult: Equatable, Sendable {
        let data: Data
        let width: Int
        let height: Int
        let minXPermille: Int
        let maxXPermille: Int
        let minYPermille: Int
        let maxYPermille: Int
        let xTicksPermille: [Int]
        let yTicksPermille: [Int]
        var midXPermille: Int { (minXPermille + maxXPermille) / 2 }
        var midYPermille: Int { (minYPermille + maxYPermille) / 2 }
    }

    /// 计算局部特写内可直接标绘的全屏 0~1000 整数网格线刻度（避开紧贴四边的 4% 窄边，保持清晰可读）。
    static func gridTicksPermille(minPermille: Int, maxPermille: Int) -> [Int] {
        let span = maxPermille - minPermille
        guard span >= 60 else { return [] }
        let step = span <= 320 ? 50 : 100
        let margin = max(8, Int((Double(span) * 0.05).rounded()))
        let first = ((minPermille + margin + step - 1) / step) * step
        let last = maxPermille - margin
        guard first <= last else { return [] }
        var ticks = [Int]()
        var value = first
        while value <= last {
            ticks.append(value)
            value += step
        }
        return ticks
    }

    static func zoomFraction(for sizeName: String) -> Double {
        switch sizeName.lowercased() {
        case "small": return 0.22
        case "large": return 0.48
        default: return 0.34
        }
    }

    /// 在归一化屏幕坐标系（左上角 0...1）中计算不越界的放大视窗矩形。
    static func planZoomRect(centerX: Double, centerY: Double, fraction: Double) -> CGRect {
        let span = min(max(fraction, 0.14), 0.65)
        let cx = min(max(centerX, 0), 1)
        let cy = min(max(centerY, 0), 1)
        let x0 = min(max(cx - span * 0.5, 0), 1.0 - span)
        let y0 = min(max(cy - span * 0.5, 0), 1.0 - span)
        return CGRect(x: x0, y: y0, width: span, height: span)
    }

    /// 从整幅画面 `CGImage` 中裁剪归一化局部视窗并编码高清特写（兼容离线仿真测试及无 `CVPixelBuffer` 场景）。
    static func zoomCrop(
        _ fullImage: CGImage,
        centerX: Double,
        centerY: Double,
        fraction: Double = 0.34,
        missedTap: CGPoint? = nil,
        maxSide: Int = 680,
        quality: Double = 0.86
    ) -> ZoomCropResult? {
        guard fullImage.width >= 16, fullImage.height >= 16 else { return nil }
        let normRect = planZoomRect(centerX: centerX, centerY: centerY, fraction: fraction)
        let fw = Double(fullImage.width), fh = Double(fullImage.height)
        let pixelRect = CGRect(
            x: normRect.minX * fw,
            y: normRect.minY * fh,
            width: max(16, normRect.width * fw),
            height: max(16, normRect.height * fh)
        ).integral.intersection(CGRect(x: 0, y: 0, width: fw, height: fh))
        guard pixelRect.width >= 8, pixelRect.height >= 8,
              let cropped = fullImage.cropping(to: pixelRect) else { return nil }
        let actualNorm = CGRect(
            x: pixelRect.minX / fw,
            y: pixelRect.minY / fh,
            width: pixelRect.width / fw,
            height: pixelRect.height / fh
        )
        return encodeZoomRegion(cropped, normalizedRect: actualNorm, missedTap: missedTap, maxSide: maxSide, quality: quality)
    }

    /// 将已裁出的原生高清区域图像渲染辅助中线刻度与可选点偏红圈，输出高清晰度 JPEG 特写。
    static func encodeZoomRegion(
        _ regionImage: CGImage,
        normalizedRect: CGRect,
        missedTap: CGPoint? = nil,
        maxSide: Int = 680,
        quality: Double = 0.86
    ) -> ZoomCropResult? {
        guard regionImage.width >= 8, regionImage.height >= 8,
              normalizedRect.width > 0.01, normalizedRect.height > 0.01 else { return nil }
        let rawMax = max(regionImage.width, regionImage.height)
        // 小源图最高放大 2.5 倍（不超过 maxSide），2K 原生高清源图保持清晰细节并封顶于 maxSide。
        let scale: Double
        if rawMax < 360 {
            scale = min(2.5, Double(maxSide) / Double(rawMax))
        } else {
            scale = min(1.0, Double(maxSide) / Double(rawMax))
        }
        let width = max(16, Int((Double(regionImage.width) * scale).rounded()))
        let height = max(16, Int((Double(regionImage.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(regionImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let minXP = Int((normalizedRect.minX * 1000).rounded())
        let maxXP = Int((normalizedRect.maxX * 1000).rounded())
        let minYP = Int((normalizedRect.minY * 1000).rounded())
        let maxYP = Int((normalizedRect.maxY * 1000).rounded())
        let xTicks = gridTicksPermille(minPermille: minXP, maxPermille: maxXP)
        let yTicks = gridTicksPermille(minPermille: minYP, maxPermille: maxYP)

        // 直接在特写图上绘制全屏 0~1000 坐标网格线与高对比度数字标签，让模型零心算直读目标控件全局坐标。
        drawZoomRuler(
            in: context,
            width: CGFloat(width),
            height: CGFloat(height),
            normalizedRect: normalizedRect,
            xTicksPermille: xTicks,
            yTicksPermille: yTicks
        )

        if let missedTap {
            let localX = (missedTap.x - normalizedRect.minX) / normalizedRect.width
            let localY = (missedTap.y - normalizedRect.minY) / normalizedRect.height
            if (-0.05...1.05).contains(localX), (-0.05...1.05).contains(localY) {
                drawTapMarker(
                    in: context,
                    width: CGFloat(width),
                    height: CGFloat(height),
                    at: CGPoint(x: min(max(localX, 0), 1), y: min(max(localY, 0), 1))
                )
            }
        }

        guard let outImage = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, outImage, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { return nil }
        return ZoomCropResult(
            data: data as Data,
            width: width,
            height: height,
            minXPermille: minXP,
            maxXPermille: maxXP,
            minYPermille: minYP,
            maxYPermille: maxYP,
            xTicksPermille: xTicks,
            yTicksPermille: yTicks
        )
    }

    private static func drawZoomRuler(
        in context: CGContext,
        width: CGFloat,
        height: CGFloat,
        normalizedRect: CGRect,
        xTicksPermille: [Int],
        yTicksPermille: [Int]
    ) {
        context.saveGState()
        context.setShouldAntialias(true)

        // 1. 全屏 0~1000 整数刻度网格细线
        context.setStrokeColor(red: 0.10, green: 0.72, blue: 1.0, alpha: 0.24)
        context.setLineWidth(1.1)
        for tickP in xTicksPermille {
            let normX = Double(tickP) / 1000.0
            let fracX = CGFloat((normX - normalizedRect.minX) / normalizedRect.width)
            guard (0.03...0.97).contains(fracX) else { continue }
            let x = width * fracX
            context.move(to: CGPoint(x: x, y: 0))
            context.addLine(to: CGPoint(x: x, y: height))
        }
        for tickP in yTicksPermille {
            let normY = Double(tickP) / 1000.0
            let fracY = CGFloat((normY - normalizedRect.minY) / normalizedRect.height)
            guard (0.03...0.97).contains(fracY) else { continue }
            // CGContext 原点在左下角，顶部屏幕坐标需翻转 y
            let y = height * (1.0 - fracY)
            context.move(to: CGPoint(x: 0, y: y))
            context.addLine(to: CGPoint(x: width, y: y))
        }
        context.strokePath()

        // 2. 顶边 x 坐标胶囊数字与左边 y 坐标胶囊数字（深底白字，深浅色界面均清晰可读）
        let fontSize = max(11, min(16, min(width, height) * 0.025))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let textColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.98)

        func drawCoordBadge(_ label: String, centerX: CGFloat, centerY: CGFloat) {
            let attrs: CFDictionary = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: textColor,
            ] as CFDictionary
            guard let attrStr = CFAttributedStringCreate(nil, label as CFString, attrs) else { return }
            let line = CTLineCreateWithAttributedString(attrStr)
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let textW = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let textH = ascent + descent
            let padX: CGFloat = 4.5, padY: CGFloat = 2.2
            let pillW = textW + padX * 2
            let pillH = textH + padY * 2
            let clampedX = min(max(centerX, pillW * 0.5 + 2), width - pillW * 0.5 - 2)
            let clampedY = min(max(centerY, pillH * 0.5 + 2), height - pillH * 0.5 - 2)
            let pillRect = CGRect(x: clampedX - pillW * 0.5, y: clampedY - pillH * 0.5, width: pillW, height: pillH)
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            context.setFillColor(red: 0.05, green: 0.08, blue: 0.14, alpha: 0.76)
            context.addPath(pillPath)
            context.fillPath()
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: pillRect.minX + padX, y: pillRect.minY + padY + descent)
            CTLineDraw(line, context)
        }

        let topBadgeY = height - max(12, fontSize * 0.85)
        for tickP in xTicksPermille {
            let fracX = CGFloat(((Double(tickP) / 1000.0) - normalizedRect.minX) / normalizedRect.width)
            guard (0.07...0.93).contains(fracX) else { continue }
            drawCoordBadge("\(tickP)", centerX: width * fracX, centerY: topBadgeY)
        }
        let leftBadgeX = max(18, fontSize * 1.45)
        for tickP in yTicksPermille {
            let fracY = CGFloat(((Double(tickP) / 1000.0) - normalizedRect.minY) / normalizedRect.height)
            guard (0.09...0.93).contains(fracY) else { continue }
            drawCoordBadge("\(tickP)", centerX: leftBadgeX, centerY: height * (1.0 - fracY))
        }

        context.restoreGState()
    }
}
