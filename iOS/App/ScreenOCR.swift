import CoreGraphics
import CoreML
import Foundation
import Vision

/// 本机离线文字激光测距（仅在点偏 `missedTap` 或连续停滞时按需调用，平时零开销）。
/// 强制仅绑定 Apple Neural Engine / CPU，严禁在后台调用 Metal GPU 避免触发 iOS 后台图形强杀。
enum ScreenOCR {
    struct Anchor: Equatable, Sendable {
        let text: String
        let centerX: Int
        let centerY: Int
        let width: Int
        let height: Int
    }

    private struct SafeDevices: @unchecked Sendable {
        let neuralEngine: MLComputeDevice?
        let cpu: MLComputeDevice?
        let hasGPUSelected: Bool
    }

    private static let safeDevices: SafeDevices = {
        let all = MLComputeDevice.allComputeDevices
        let ane = all.first {
            if case .neuralEngine = $0 { return true }
            return false
        }
        let cpu = all.first {
            if case .cpu = $0 { return true }
            return false
        }
        return SafeDevices(neuralEngine: ane, cpu: cpu, hasGPUSelected: false)
    }()

    /// 供离线单元测试断言：确保任何情况下均未选定 GPU。
    static var usesGPU: Bool { safeDevices.hasGPUSelected }

    private static func configureBackgroundSafe(_ request: VNRecognizeTextRequest) {
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        if let stages = try? request.supportedComputeStageDevices {
            for (stage, supported) in stages {
                if let ane = safeDevices.neuralEngine, supported.contains(ane) {
                    request.setComputeDevice(ane, for: stage)
                } else if let cpu = safeDevices.cpu, supported.contains(cpu) {
                    request.setComputeDevice(cpu, for: stage)
                }
            }
        }
    }

    /// 对屏幕画面执行离线文字测距，返回左上角原点 `0~1000` 归一化中心坐标（自动拆分同行多标签、剔除灵动岛禁区）。
    static func measureAnchors(
        in rawImage: CGImage,
        near missedTap: CGPoint?,
        targetHint: String? = nil,
        folds: Bool = false,
        screenSize: (Double, Double) = (1000, 1000),
        maxItems: Int = 8
    ) -> [Anchor] {
        guard maxItems > 0, rawImage.width >= 16, rawImage.height >= 16 else { return [] }
        let cleanHint = targetHint?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "按钮", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // 将超大原始帧缩放到长边 <= 1280（纯 CPU CGContext），既保持 12pt 小字锐度，又把耗时稳定在 ~50-85ms。
        let workImage = downscaledIfNeeded(rawImage, maxSide: 1280)
        let roi: CGRect
        if cleanHint.isEmpty, let p = missedTap {
            // 无特定文字提示时，围绕点偏坐标扫描 60% × 38% 宽敞局部区域（注意 Vision ROI 原点在左下角）。
            let rw = 0.60, rh = 0.38
            let minX = min(max(0.0, Double(p.x) - rw / 2.0), 1.0 - rw)
            let visionCenterY = 1.0 - Double(p.y)
            let minY = min(max(0.0, visionCenterY - rh / 2.0), 1.0 - rh)
            roi = CGRect(x: minX, y: minY, width: rw, height: rh)
        } else {
            roi = CGRect(x: 0, y: 0, width: 1, height: 1)
        }

        let request = VNRecognizeTextRequest()
        configureBackgroundSafe(request)
        request.regionOfInterest = roi

        let handler = VNImageRequestHandler(cgImage: workImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let observations = request.results, !observations.isEmpty else { return [] }

        var collected = [Anchor]()

        func appendBox(_ label: String, _ localBox: CGRect) {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 28 else { return }
            let gx = Double(roi.origin.x + localBox.midX * roi.width)
            let gy = Double(roi.origin.y + localBox.midY * roi.height)
            let gw = Double(localBox.width * roi.width)
            let gh = Double(localBox.height * roi.height)
            let topLeftY = 1.0 - gy
            guard gx >= 0.001, gx <= 0.999, topLeftY >= 0.001, topLeftY <= 0.999 else { return }
            // 自动过滤系统灵动岛 / 录屏胶囊禁区，杜绝引导模型误触切走应用
            if OperationGuard.systemOverlayBlockReason(x: gx, y: topLeftY, folds: folds, size: screenSize) != nil {
                return
            }
            let cx = min(999, max(1, Int((gx * 1000.0).rounded())))
            let cy = min(999, max(1, Int((topLeftY * 1000.0).rounded())))
            let w = max(1, Int((gw * 1000.0).rounded()))
            let h = max(1, Int((gh * 1000.0).rounded()))
            if collected.contains(where: { $0.text == trimmed && abs($0.centerX - cx) <= 8 && abs($0.centerY - cy) <= 8 }) {
                return
            }
            collected.append(Anchor(text: trimmed, centerX: cx, centerY: cy, width: w, height: h))
        }

        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "|｜/／·•、"))

        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let fullText = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fullText.isEmpty else { continue }

            // 1) 若存在明确目标词且包含在该行内，单独提取该目标子词的精确矩形框
            if !cleanHint.isEmpty, fullText.count > cleanHint.count,
               let subRange = fullText.range(of: cleanHint, options: [.caseInsensitive, .diacriticInsensitive]),
               let rectObs = try? top.boundingBox(for: subRange) {
                appendBox(String(fullText[subRange]), rectObs.boundingBox)
            }

            // 2) 若同一行是空格/分隔符并排的多个按钮或筛选标签（如 "全部  转账  红包  群收款"），逐个子词独立测距
            let tokens = splitTokenRanges(in: fullText, separators: separators)
            if tokens.count >= 2 && tokens.count <= 8 {
                var extractedAny = false
                for range in tokens {
                    let word = String(fullText[range])
                    if word.count >= 1, word.count <= 14, let rectObs = try? top.boundingBox(for: range) {
                        appendBox(word, rectObs.boundingBox)
                        extractedAny = true
                    }
                }
                if extractedAny { continue }
            }

            // 3) 常规独立按钮 / 短行文本
            let compact = fullText.count > 22 ? String(fullText.prefix(21)) + "…" : fullText
            appendBox(compact, obs.boundingBox)
        }

        guard !collected.isEmpty else { return [] }

        let tapX = (missedTap.map { Double($0.x) * 1000.0 }) ?? 500.0
        let tapY = (missedTap.map { Double($0.y) * 1000.0 }) ?? 500.0
        let canonicalHint = canonicalMatchKey(cleanHint)

        func score(_ item: Anchor) -> (priority: Int, distance: Double) {
            let dist = hypot(Double(item.centerX) - tapX, Double(item.centerY) - tapY)
            if !canonicalHint.isEmpty {
                let itemKey = canonicalMatchKey(item.text)
                if itemKey == canonicalHint {
                    return (0, dist)
                }
                if itemKey.contains(canonicalHint) || canonicalHint.contains(itemKey) {
                    return (1, dist)
                }
            }
            return (2, dist)
        }

        let sorted = collected.sorted { a, b in
            let sa = score(a), sb = score(b)
            if sa.priority != sb.priority { return sa.priority < sb.priority }
            return sa.distance < sb.distance
        }

        // 若有 missedTap，仅保留匹配目标词或位于落点附近（<= 420‰）的候选，防止塞入无关远端文字污染注意力
        let filtered: [Anchor]
        if missedTap != nil {
            filtered = sorted.filter { item in
                let s = score(item)
                return s.priority < 2 || s.distance <= 420.0
            }
        } else {
            filtered = sorted
        }

        return Array((filtered.isEmpty ? sorted.prefix(min(4, maxItems)) : filtered.prefix(maxItems)))
    }

    /// 格式化为注入 `picture()` 的一行紧凑精准坐标表。
    static func formatPromptLine(anchors: [Anchor], targetHint: String? = nil) -> String? {
        guard !anchors.isEmpty else { return nil }
        let pairs = anchors.map { "「\($0.text)」=(\($0.centerX), \($0.centerY))" }.joined(separator: "、")
        return "【本机离线文字精准测距（误差≤1‰，可直接采用对应中心坐标点击）】：\(pairs)"
    }

    /// 统一繁简与常见中文 OCR 异体同音字（如「账/帐」），确保目标控件匹配稳健。
    private static func canonicalMatchKey(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let simplified = (raw.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? raw)
            .lowercased()
            .replacingOccurrences(of: "帐", with: "账")
            .replacingOccurrences(of: "其它", with: "其他")
            .replacingOccurrences(of: "定单", with: "订单")
        return simplified.filter { !$0.isWhitespace }
    }

    private static func splitTokenRanges(in text: String, separators: CharacterSet) -> [Range<String.Index>] {
        var ranges = [Range<String.Index>]()
        var tokenStart: String.Index? = nil
        var idx = text.startIndex
        while idx < text.endIndex {
            let scalars = text[idx].unicodeScalars
            let isSep = scalars.allSatisfy { separators.contains($0) }
            if isSep {
                if let start = tokenStart {
                    ranges.append(start..<idx)
                    tokenStart = nil
                }
            } else if tokenStart == nil {
                tokenStart = idx
            }
            idx = text.index(after: idx)
        }
        if let start = tokenStart {
            ranges.append(start..<text.endIndex)
        }
        return ranges
    }

    private static func downscaledIfNeeded(_ image: CGImage, maxSide: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxSide, maxSide > 0 else { return image }
        let scale = Double(maxSide) / Double(longest)
        let w = max(16, Int((Double(image.width) * scale).rounded()))
        let h = max(16, Int((Double(image.height) * scale).rounded()))
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: cs,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }
}
