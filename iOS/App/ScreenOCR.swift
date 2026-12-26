import CoreGraphics
import CoreML
import Foundation
import Vision

/// 本机离线文字激光测距（涵盖点击前 20ms 局部磁吸校准、主动高清读字工具 `read_screen_text` 与点偏纠偏参考）。
/// 强制仅绑定 Apple Neural Engine / CPU，严禁在后台调用 Metal GPU 避免触发 iOS 后台图形强杀。
enum ScreenOCR {
    struct Anchor: Equatable, Sendable {
        let text: String
        let centerX: Int
        let centerY: Int
        let width: Int
        let height: Int
    }

    /// 纯图标或泛化结构词：此类控件本身不展示对应文字，跳过文字磁吸以防误拉到邻近文本上。
    private static let nonTextVisualLabels: Set<String> = [
        "图标", "头像", "图片", "照片", "返回", "返回箭头", "返回键", "关闭", "叉号", "加号",
        "更多", "三点", "输入框", "搜索框", "编辑框", "文本框", "空白", "空白处", "背景",
        "开关", "勾选框", "复选框", "圆圈", "箭头", "滑块", "红点",
        "icon", "close", "back", "avatar", "input", "checkbox", "switch",
    ]

    private static let trailingControlNouns: [String] = [
        "标签页", "按钮", "按键", "标签", "选项", "入口", "菜单", "会话", "卡片", "区域", "栏", "项",
        " button", " tab",
    ]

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

    private static func configureBackgroundSafe(
        _ request: VNRecognizeTextRequest,
        asciiOnly: Bool = false,
        languageCorrection: Bool = true
    ) {
        request.recognitionLevel = .accurate
        request.recognitionLanguages = asciiOnly ? ["en-US"] : ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = asciiOnly ? false : languageCorrection
        if asciiOnly {
            request.minimumTextHeight = 0.012
        }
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

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            ($0.value >= 0x4E00 && $0.value <= 0x9FFF)
                || ($0.value >= 0x3400 && $0.value <= 0x4DBF)
                || ($0.value >= 0x3040 && $0.value <= 0x30FF)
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
        return "【离线文字坐标参考（0~1000 中心点）】：\(pairs)"
    }

    /// 点击前局部离线磁吸校准：围绕模型预测落点扫描 36%×30% 局部画面，若 `target` 文字标签在 `135‰` 半径内存在唯一匹配锚点，
    /// 直接微调吸附至该文字框几何正中心；纯图标、距离过远或存在并列重名候选时返回 `nil` 保留原坐标。
    static func snapTapPoint(
        in rawImage: CGImage,
        estimated: CGPoint,
        target: String,
        folds: Bool = false,
        screenSize: (Double, Double) = (1000, 1000)
    ) -> (snapped: CGPoint, matchedText: String)? {
        guard rawImage.width >= 16, rawImage.height >= 16,
              estimated.x.isFinite, estimated.y.isFinite,
              (0.0...1.0).contains(estimated.x), (0.0...1.0).contains(estimated.y),
              let cleanLabel = extractSnapTargetLabel(from: target) else {
            return nil
        }
        let targetKey = canonicalMatchKey(cleanLabel)
        let rawKey = canonicalMatchKey(target)
        guard !targetKey.isEmpty else { return nil }
        let hasCJK = containsCJK(cleanLabel)

        let workImage = downscaledIfNeeded(rawImage, maxSide: 1600)
        let rw = 0.36, rh = 0.30
        let minX = min(max(0.0, Double(estimated.x) - rw / 2.0), 1.0 - rw)
        let visionCenterY = 1.0 - Double(estimated.y)
        let minY = min(max(0.0, visionCenterY - rh / 2.0), 1.0 - rh)
        let roi = CGRect(x: minX, y: minY, width: rw, height: rh)

        let request = VNRecognizeTextRequest()
        configureBackgroundSafe(request, asciiOnly: !hasCJK, languageCorrection: hasCJK && cleanLabel.count > 2)
        request.regionOfInterest = roi

        let handler = VNImageRequestHandler(cgImage: workImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observations = request.results, !observations.isEmpty else { return nil }

        var anchors = [Anchor]()
        func appendCandidate(_ label: String, _ localBox: CGRect) {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 20 else { return }
            let gx = Double(roi.origin.x + localBox.midX * roi.width)
            let gy = Double(roi.origin.y + localBox.midY * roi.height)
            let gw = Double(localBox.width * roi.width)
            let gh = Double(localBox.height * roi.height)
            let topLeftY = 1.0 - gy
            guard gx >= 0.001, gx <= 0.999, topLeftY >= 0.001, topLeftY <= 0.999 else { return }
            if OperationGuard.systemOverlayBlockReason(x: gx, y: topLeftY, folds: folds, size: screenSize) != nil {
                return
            }
            let cx = min(999, max(1, Int((gx * 1000.0).rounded())))
            let cy = min(999, max(1, Int((topLeftY * 1000.0).rounded())))
            let w = max(1, Int((gw * 1000.0).rounded()))
            let h = max(1, Int((gh * 1000.0).rounded()))
            if anchors.contains(where: { canonicalMatchKey($0.text) == canonicalMatchKey(trimmed) && abs($0.centerX - cx) <= 10 && abs($0.centerY - cy) <= 10 }) {
                return
            }
            anchors.append(Anchor(text: trimmed, centerX: cx, centerY: cy, width: w, height: h))
        }

        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "|｜/／·•、"))
        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let fullText = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fullText.isEmpty else { continue }

            if fullText.count > cleanLabel.count,
               let subRange = fullText.range(of: cleanLabel, options: [.caseInsensitive, .diacriticInsensitive]),
               let rectObs = try? top.boundingBox(for: subRange) {
                appendCandidate(String(fullText[subRange]), rectObs.boundingBox)
            }

            let tokens = splitTokenRanges(in: fullText, separators: separators)
            if tokens.count >= 2 && tokens.count <= 8 {
                var splitAny = false
                for range in tokens {
                    let word = String(fullText[range])
                    if word.count >= 1, word.count <= 14, let rectObs = try? top.boundingBox(for: range) {
                        appendCandidate(word, rectObs.boundingBox)
                        splitAny = true
                    }
                }
                if splitAny { continue }
            }

            if fullText.count <= 20 {
                appendCandidate(fullText, obs.boundingBox)
            }
        }

        let estX = Double(estimated.x) * 1000.0
        let estY = Double(estimated.y) * 1000.0
        struct ScoredMatch {
            let anchor: Anchor
            let tier: Int
            let distance: Double
        }

        var matches = [ScoredMatch]()
        for item in anchors {
            let dist = hypot(Double(item.centerX) - estX, Double(item.centerY) - estY)
            guard dist <= 135.0 else { continue }
            let itemKey = canonicalMatchKey(item.text)
            guard !itemKey.isEmpty else { continue }
            let tier: Int
            if itemKey == targetKey || (!rawKey.isEmpty && targetKey.count >= 2 && itemKey == rawKey) {
                tier = 0
            } else if targetKey.count >= 2, itemKey.count >= 2,
                      (itemKey.count <= targetKey.count + 2 && itemKey.contains(targetKey))
                        || (targetKey.count <= itemKey.count + 2 && targetKey.contains(itemKey)) {
                tier = 1
            } else {
                continue
            }
            if let existingIdx = matches.firstIndex(where: { abs($0.anchor.centerX - item.centerX) <= 10 && abs($0.anchor.centerY - item.centerY) <= 10 }) {
                if (tier, dist) < (matches[existingIdx].tier, matches[existingIdx].distance) {
                    matches[existingIdx] = ScoredMatch(anchor: item, tier: tier, distance: dist)
                }
            } else {
                matches.append(ScoredMatch(anchor: item, tier: tier, distance: dist))
            }
        }

        guard !matches.isEmpty else { return nil }
        matches.sort { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            return a.distance < b.distance
        }
        let best = matches[0]
        // 若同优先级在邻近范围存在第二个同名/相近按钮（如上下紧挨的两个「删除」），放弃自动吸附以免串行
        if matches.count >= 2 {
            let second = matches[1]
            if second.tier == best.tier && second.distance <= best.distance + 35.0 {
                return nil
            }
        }

        let snapped = CGPoint(x: Double(best.anchor.centerX) / 1000.0, y: Double(best.anchor.centerY) / 1000.0)
        guard OperationGuard.systemOverlayBlockReason(x: snapped.x, y: snapped.y, folds: folds, size: screenSize) == nil else {
            return nil
        }
        guard hypot(snapped.x - estimated.x, snapped.y - estimated.y) >= 0.004 else {
            return nil
        }
        return (snapped: snapped, matchedText: best.anchor.text)
    }

    struct BatchTapResult: Equatable, Sendable {
        let points: [CGPoint]
        let notes: [String]
        let calibratedCount: Int
    }

    /// 批量连点（`tap` + `then` 链式按键）单次全屏离线校准：
    /// 1) 对当前静态键盘/页面仅做一次全屏 Vision OCR（纯数字/英文按键自动切 `en-US` 无语言脑补模式，提升单数字圆键检出率并杜绝把退格图标误认成 `C`）；
    /// 2) 在 `235‰` 半径内把有唯一精确匹配的按键直接吸附至真实中心；
    /// 3) 对独立运算符号或细笔画字符（如 `+`、`−`、`×`、`÷`、`=`、`1`），利用同横排已校准邻键偏移或全批次一致系统偏移做几何协同对齐。
    static func snapTapBatch(
        in rawImage: CGImage,
        points: [CGPoint],
        targets: [String],
        folds: Bool = false,
        screenSize: (Double, Double) = (1000, 1000)
    ) -> BatchTapResult {
        guard points.count >= 2, rawImage.width >= 16, rawImage.height >= 16 else {
            return BatchTapResult(points: points, notes: [], calibratedCount: 0)
        }
        let cleanLabels: [String?] = points.indices.map { idx in
            guard idx < targets.count else { return nil }
            return extractSnapTargetLabel(from: targets[idx])
        }
        guard cleanLabels.contains(where: { $0 != nil }) else {
            return BatchTapResult(points: points, notes: [], calibratedCount: 0)
        }
        let hasAnyCJK = cleanLabels.compactMap { $0 }.contains { containsCJK($0) }
        let workImage = downscaledIfNeeded(rawImage, maxSide: 1600)

        let request = VNRecognizeTextRequest()
        configureBackgroundSafe(request, asciiOnly: !hasAnyCJK, languageCorrection: hasAnyCJK)
        let handler = VNImageRequestHandler(cgImage: workImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return BatchTapResult(points: points, notes: [], calibratedCount: 0)
        }
        guard let observations = request.results, !observations.isEmpty else {
            return BatchTapResult(points: points, notes: [], calibratedCount: 0)
        }

        var anchors = [Anchor]()
        func appendAnchor(_ label: String, _ box: CGRect) {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 20 else { return }
            let gx = Double(box.midX)
            let topLeftY = 1.0 - Double(box.midY)
            guard gx >= 0.001, gx <= 0.999, topLeftY >= 0.001, topLeftY <= 0.999 else { return }
            if OperationGuard.systemOverlayBlockReason(x: gx, y: topLeftY, folds: folds, size: screenSize) != nil {
                return
            }
            let cx = min(999, max(1, Int((gx * 1000.0).rounded())))
            let cy = min(999, max(1, Int((topLeftY * 1000.0).rounded())))
            let w = max(1, Int((Double(box.width) * 1000.0).rounded()))
            let h = max(1, Int((Double(box.height) * 1000.0).rounded()))
            if anchors.contains(where: { canonicalMatchKey($0.text) == canonicalMatchKey(trimmed) && abs($0.centerX - cx) <= 10 && abs($0.centerY - cy) <= 10 }) {
                return
            }
            anchors.append(Anchor(text: trimmed, centerX: cx, centerY: cy, width: w, height: h))
        }

        let uniqueTargets = Set(cleanLabels.compactMap { $0 }.filter { $0.count >= 2 })
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "|｜/／·•、"))
        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let fullText = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fullText.isEmpty else { continue }

            for hint in uniqueTargets where fullText.count > hint.count {
                if let subRange = fullText.range(of: hint, options: [.caseInsensitive, .diacriticInsensitive]),
                   let rectObs = try? top.boundingBox(for: subRange) {
                    appendAnchor(String(fullText[subRange]), rectObs.boundingBox)
                }
            }

            let tokens = splitTokenRanges(in: fullText, separators: separators)
            if tokens.count >= 2 && tokens.count <= 8 {
                var splitAny = false
                for range in tokens {
                    let word = String(fullText[range])
                    if word.count >= 1, word.count <= 14, let rectObs = try? top.boundingBox(for: range) {
                        appendAnchor(word, rectObs.boundingBox)
                        splitAny = true
                    }
                }
                if splitAny { continue }
            }

            if fullText.count <= 20 {
                appendAnchor(fullText, obs.boundingBox)
            }
        }

        guard !anchors.isEmpty else {
            return BatchTapResult(points: points, notes: [], calibratedCount: 0)
        }

        struct DirectHit {
            let snapped: CGPoint
            let label: String
            let dx: Double
            let dy: Double
        }

        var directHits = [Int: DirectHit]()
        var outPoints = points
        var notes = [String]()
        var seenNotes = Set<String>()
        var calibrated = 0

        for idx in points.indices {
            guard let clean = cleanLabels[idx] else { continue }
            let targetKey = canonicalMatchKey(clean)
            guard !targetKey.isEmpty else { continue }
            let est = points[idx]
            let estX = Double(est.x) * 1000.0
            let estY = Double(est.y) * 1000.0

            struct Candidate {
                let anchor: Anchor
                let tier: Int
                let distance: Double
            }
            var cands = [Candidate]()
            for item in anchors {
                let dist = hypot(Double(item.centerX) - estX, Double(item.centerY) - estY)
                guard dist <= 235.0 else { continue }
                let itemKey = canonicalMatchKey(item.text)
                guard !itemKey.isEmpty else { continue }
                let tier: Int
                if itemKey == targetKey {
                    tier = 0
                } else if targetKey.count >= 2, itemKey.count >= 2,
                          (itemKey.count <= targetKey.count + 2 && itemKey.contains(targetKey))
                            || (targetKey.count <= itemKey.count + 2 && targetKey.contains(itemKey)) {
                    tier = 1
                } else {
                    continue
                }
                if let existing = cands.firstIndex(where: { abs($0.anchor.centerX - item.centerX) <= 10 && abs($0.anchor.centerY - item.centerY) <= 10 }) {
                    if (tier, dist) < (cands[existing].tier, cands[existing].distance) {
                        cands[existing] = Candidate(anchor: item, tier: tier, distance: dist)
                    }
                } else {
                    cands.append(Candidate(anchor: item, tier: tier, distance: dist))
                }
            }
            guard !cands.isEmpty else { continue }
            cands.sort { $0.tier != $1.tier ? $0.tier < $1.tier : $0.distance < $1.distance }
            let best = cands[0]
            if cands.count >= 2 {
                let second = cands[1]
                if second.tier == best.tier && second.distance <= best.distance + 35.0 {
                    continue
                }
            }
            let snapped = CGPoint(x: Double(best.anchor.centerX) / 1000.0, y: Double(best.anchor.centerY) / 1000.0)
            guard OperationGuard.systemOverlayBlockReason(x: snapped.x, y: snapped.y, folds: folds, size: screenSize) == nil else {
                continue
            }
            let dx = Double(snapped.x - est.x)
            let dy = Double(snapped.y - est.y)
            directHits[idx] = DirectHit(snapped: snapped, label: best.anchor.text, dx: dx, dy: dy)
            if hypot(dx, dy) >= 0.004 {
                outPoints[idx] = snapped
                calibrated += 1
                let note = "「\(best.anchor.text)」→(\(best.anchor.centerX),\(best.anchor.centerY))"
                if seenNotes.insert(note).inserted { notes.append(note) }
            }
        }

        // 几何协同对齐：对 Vision 未单独输出的符号键/细笔画字符（如 +、-、×、÷、=、1），借用同横排邻键或全局一致偏移校准
        if directHits.count >= 2 {
            func median(_ values: [Double]) -> Double {
                let s = values.sorted()
                let mid = s.count / 2
                return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) * 0.5
            }
            let allHits = Array(directHits.values)
            let allDxs = allHits.map(\.dx)
            let allDys = allHits.map(\.dy)
            let globalConsistentDown = allDys.allSatisfy { $0 >= 0.035 }
            let globalConsistentUp = allDys.allSatisfy { $0 <= -0.035 }
            let globalXSpread = (allDxs.max() ?? 0) - (allDxs.min() ?? 0)

            for idx in points.indices where directHits[idx] == nil {
                guard idx < targets.count else { continue }
                let rawTag = targets[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawTag.isEmpty, !nonTextVisualLabels.contains(rawTag.lowercased()) else { continue }
                let est = points[idx]

                // 优先：同一预测横排（|y_j - y_i| <= 32‰）已命中锚点的中位偏移
                let rowPeers = directHits.compactMap { (j, hit) -> DirectHit? in
                    abs(Double(points[j].y - est.y)) <= 0.032 ? hit : nil
                }
                var inferredShift: (dx: Double, dy: Double)? = nil
                if !rowPeers.isEmpty {
                    let rDxs = rowPeers.map(\.dx)
                    let rDys = rowPeers.map(\.dy)
                    let ySpread = (rDys.max() ?? 0) - (rDys.min() ?? 0)
                    let xSpread = (rDxs.max() ?? 0) - (rDxs.min() ?? 0)
                    if (rowPeers.count >= 2 && ySpread <= 0.045 && xSpread <= 0.060)
                        || (rowPeers.count == 1 && abs(rDxs[0]) <= 0.055 && abs(rDys[0]) <= 0.235) {
                        inferredShift = (median(rDxs), median(rDys))
                    }
                }

                // 其次：当全批次所有已识别锚点均朝同一纵向偏移 >= 35‰ 时，施加保守全局系统偏移
                if inferredShift == nil, (globalConsistentDown || globalConsistentUp), globalXSpread <= 0.065 {
                    let medDx = min(max(median(allDxs), -0.045), 0.045)
                    let medDy = median(allDys)
                    let minAbsDy = allDys.map(abs).min() ?? 0
                    let mag = min(abs(medDy), minAbsDy + 0.025, 0.095)
                    inferredShift = (medDx, medDy >= 0 ? mag : -mag)
                }

                if let shift = inferredShift, hypot(shift.dx, shift.dy) >= 0.006 {
                    let sx = min(max(Double(est.x) + shift.dx, 0.005), 0.995)
                    let sy = min(max(Double(est.y) + shift.dy, 0.005), 0.995)
                    guard OperationGuard.systemOverlayBlockReason(x: sx, y: sy, folds: folds, size: screenSize) == nil else {
                        continue
                    }
                    outPoints[idx] = CGPoint(x: sx, y: sy)
                    calibrated += 1
                    let cx = Int((sx * 1000.0).rounded())
                    let cy = Int((sy * 1000.0).rounded())
                    let note = "「\(rawTag)」→(\(cx),\(cy))"
                    if seenNotes.insert(note).inserted { notes.append(note) }
                }
            }
        }

        return BatchTapResult(points: outPoints, notes: notes, calibratedCount: calibrated)
    }

    /// 主动高清读屏（`read_screen_text`）：在无缩放损耗的原始画面（长边上限 1600px）上提取完整小字、长单号、金额及 `0~1000` 中心坐标。
    static func readScreenText(
        in rawImage: CGImage,
        query: String? = nil,
        folds: Bool = false,
        screenSize: (Double, Double) = (1000, 1000),
        maxItems: Int = 30
    ) -> String {
        guard maxItems > 0, rawImage.width >= 16, rawImage.height >= 16 else {
            return "当前屏幕未识别到清晰文字。"
        }
        let cleanQuery = (query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let workImage = downscaledIfNeeded(rawImage, maxSide: 1600)

        let request = VNRecognizeTextRequest()
        configureBackgroundSafe(request)
        let handler = VNImageRequestHandler(cgImage: workImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return "当前屏幕未识别到清晰文字。"
        }
        guard let observations = request.results, !observations.isEmpty else {
            return "当前屏幕未识别到清晰文字。"
        }

        var collected = [Anchor]()
        func appendItem(_ label: String, _ box: CGRect) {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let clipped = trimmed.count > 84 ? String(trimmed.prefix(83)) + "…" : trimmed
            let gx = Double(box.midX)
            let topLeftY = 1.0 - Double(box.midY)
            guard gx >= 0.001, gx <= 0.999, topLeftY >= 0.001, topLeftY <= 0.999 else { return }
            if OperationGuard.systemOverlayBlockReason(x: gx, y: topLeftY, folds: folds, size: screenSize) != nil {
                return
            }
            let cx = min(999, max(1, Int((gx * 1000.0).rounded())))
            let cy = min(999, max(1, Int((topLeftY * 1000.0).rounded())))
            let w = max(1, Int((Double(box.width) * 1000.0).rounded()))
            let h = max(1, Int((Double(box.height) * 1000.0).rounded()))
            if collected.contains(where: { $0.text == clipped && abs($0.centerX - cx) <= 8 && abs($0.centerY - cy) <= 8 }) {
                return
            }
            collected.append(Anchor(text: clipped, centerX: cx, centerY: cy, width: w, height: h))
        }

        let tabSeparators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "|｜/／"))
        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let fullText = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fullText.isEmpty else { continue }

            // 完整保留整行文字（保证长快递单号、交易流水号、金额数字不丢失）
            appendItem(fullText, obs.boundingBox)

            // 若传入了 query 且命中行内子词，同时给出该子词的精确独立坐标
            if !cleanQuery.isEmpty, fullText.count > cleanQuery.count,
               let subRange = fullText.range(of: cleanQuery, options: [.caseInsensitive, .diacriticInsensitive]),
               let rectObs = try? top.boundingBox(for: subRange) {
                appendItem(String(fullText[subRange]), rectObs.boundingBox)
            }

            // 若同行是并排短标签栏（2~6 个短词且非带冒号键值行），额外拆出各标签独立点击中心
            if !fullText.contains(":") && !fullText.contains("：") && fullText.count <= 32 {
                let tokens = splitTokenRanges(in: fullText, separators: tabSeparators)
                if (2...6).contains(tokens.count), tokens.allSatisfy({ fullText[$0].count <= 8 }) {
                    for range in tokens {
                        if let rectObs = try? top.boundingBox(for: range) {
                            appendItem(String(fullText[range]), rectObs.boundingBox)
                        }
                    }
                }
            }
        }

        guard !collected.isEmpty else {
            return "当前屏幕未识别到清晰文字。"
        }

        // 按人类阅读顺序排列（先按约 18‰ 行高分桶从上到下，同行内从左到右）
        let sorted = collected.sorted { a, b in
            let rowA = a.centerY / 18
            let rowB = b.centerY / 18
            if rowA != rowB { return rowA < rowB }
            return a.centerX < b.centerX
        }

        if !cleanQuery.isEmpty {
            let qKey = canonicalMatchKey(cleanQuery)
            let matched = sorted.filter { item in
                (!qKey.isEmpty && canonicalMatchKey(item.text).contains(qKey))
                    || item.text.localizedCaseInsensitiveContains(cleanQuery)
            }
            if !matched.isEmpty {
                let lines = matched.prefix(maxItems).map { "- 「\($0.text)」=(\($0.centerX), \($0.centerY))" }.joined(separator: "\n")
                return "匹配「\(cleanQuery)」的屏幕高清文字与中心坐标（0~1000）：\n\(lines)"
            }
            let fallback = sorted.prefix(min(12, maxItems)).map { "「\($0.text)」=(\($0.centerX), \($0.centerY))" }.joined(separator: "、")
            return "当前屏幕未找到包含「\(cleanQuery)」的文字。本屏可见文字参考：\(fallback)"
        }

        let lines = sorted.prefix(maxItems).map { "- 「\($0.text)」=(\($0.centerX), \($0.centerY))" }.joined(separator: "\n")
        return "屏幕高清文字与中心坐标（0~1000）：\n\(lines)"
    }

    private static func extractSnapTargetLabel(from raw: String) -> String? {
        let quoteChars = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "「」『』“”\"'[]()（）【】"))
        var cleaned = raw.trimmingCharacters(in: quoteChars)
        guard !cleaned.isEmpty, cleaned.count <= 18 else { return nil }
        if nonTextVisualLabels.contains(cleaned.lowercased()) {
            return nil
        }
        for suffix in trailingControlNouns where cleaned.lowercased().hasSuffix(suffix) {
            let candidate = String(cleaned.dropLast(suffix.count)).trimmingCharacters(in: quoteChars)
            let hasMeaningfulLabel = candidate.contains(where: { $0.unicodeScalars.contains(where: { $0.value >= 0x4E00 && $0.value <= 0x9FFF }) })
                || candidate.filter({ $0.isLetter || $0.isNumber }).count >= 2
            if hasMeaningfulLabel {
                cleaned = candidate
                break
            }
        }
        guard !cleaned.isEmpty,
              !nonTextVisualLabels.contains(cleaned.lowercased()),
              cleaned.contains(where: { $0.isLetter || $0.isNumber }) else {
            return nil
        }
        return cleaned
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

    /// 提取相册缩略图上最醒目的大字特征（供选图九宫格视觉对齐使用）。
    /// 仅使用 ANE / CPU，自动跳过顶部极窄状态栏碎字，按字号高度优先保留缩略图肉眼可见的标题或数字。
    static func thumbnailSnippet(
        in rawImage: CGImage,
        maxSegments: Int = 3,
        maxChars: Int = 28
    ) -> String? {
        guard maxSegments > 0, maxChars > 0, rawImage.width >= 16, rawImage.height >= 16 else { return nil }
        let workImage = downscaledIfNeeded(rawImage, maxSide: 420)
        let request = VNRecognizeTextRequest()
        configureBackgroundSafe(request, asciiOnly: false, languageCorrection: false)
        request.minimumTextHeight = 0.030

        let handler = VNImageRequestHandler(cgImage: workImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observations = request.results, !observations.isEmpty else { return nil }

        let isPortrait = rawImage.height > rawImage.width
        struct Candidate {
            let text: String
            let score: Double
            let inTopStatusBar: Bool
        }
        var candidates = [Candidate]()
        for obs in observations {
            guard let top = obs.topCandidates(1).first, top.confidence >= 0.35 else { continue }
            let raw = top.string
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: " ")
            guard !raw.isEmpty else { continue }
            let meaningful = containsCJK(raw) || raw.filter({ $0.isLetter || $0.isNumber }).count >= 2
            guard meaningful else { continue }
            let box = obs.boundingBox
            let inStatus = isPortrait && box.midY > 0.93 && box.height < 0.045
            let prominence = Double(box.height) * (0.82 + 0.18 * Double(box.midY))
            candidates.append(Candidate(text: raw, score: prominence, inTopStatusBar: inStatus))
        }
        guard !candidates.isEmpty else { return nil }

        let nonStatus = candidates.filter { !$0.inTopStatusBar }
        let pool = (nonStatus.isEmpty ? candidates : nonStatus).sorted { $0.score > $1.score }

        var chosen = [String]()
        var seenKeys = Set<String>()
        var usedChars = 0
        for item in pool {
            if chosen.count >= maxSegments { break }
            let trimmed = item.text.count > 12 ? String(item.text.prefix(12)) : item.text
            let key = canonicalMatchKey(trimmed)
            guard !key.isEmpty, !seenKeys.contains(key) else { continue }
            let nextCost = trimmed.count + (chosen.isEmpty ? 0 : 3)
            if !chosen.isEmpty && usedChars + nextCost > maxChars { continue }
            seenKeys.insert(key)
            chosen.append(trimmed)
            usedChars += nextCost
        }
        return chosen.isEmpty ? nil : chosen.joined(separator: " / ")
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
