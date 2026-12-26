import CoreGraphics
import Foundation
#if os(iOS)
import Photos
import UIKit
#endif

/// 按需读取本机相册最新照片/截图的时间顺序与缩略图视觉特征。
/// 仅在用户指令明确涉及照片、截图或相册选图时触发，帮助视觉模型在「上新下旧（系统 PHPicker）」与
/// 「上旧下新（聊天内置相册/系统图库）」两种相反排序界面中准确锁定最新图片。
enum PhotoLibraryContext {
    struct Entry: Equatable, Sendable {
        /// 在「最近项目」全量图片中的倒序名次（1 = 最新第1张；0 表示排在前6张之后的补充截屏）。
        let rank: Int
        let createdAt: Date
        let isScreenshot: Bool
        let width: Int
        let height: Int
        let tone: String
        let textSnippet: String?

        var aspectLabel: String {
            guard width > 0, height > 0 else { return "图片" }
            if Double(width) > Double(height) * 1.15 { return "横图" }
            if Double(height) > Double(width) * 1.15 { return "竖图" }
            return "方图"
        }
    }

    private static let directKeywords: [String] = [
        "截图", "截屏", "屏幕快照",
        "照片", "相片", "图片", "相册", "图库", "最近项目",
        "原图", "实况图", "选图", "发图", "传图", "配图", "晒图", "长图",
        "最新图", "刚拍", "刚截",
        "screenshot", "camera roll", "photo library",
    ]

    private static let compoundTailPatterns: [String] = [
        "张图", "拍的图", "截的图", "存的图", "保存的图", "发的图", "那张图", "这张图", "两张图", "几张图",
    ]

    private static let screenshotKeywords: [String] = [
        "截图", "截屏", "屏幕快照", "刚截", "截的图", "screenshot",
    ]

    /// 判断用户指令是否涉及照片、截图或相册操作（严格避开「高德地图 / 图书馆 / 图标」等无关词）。
    static func requestsPhotoContext(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if directKeywords.contains(where: { lower.contains($0) }) {
            return true
        }
        if compoundTailPatterns.contains(where: { lower.contains($0) }) {
            return true
        }
        // 识别英文独立词 photo / picture（避免误撞 telephoto 等无关词）
        let latinTokens = lower.split { !$0.isASCII || !$0.isLetter }
        if latinTokens.contains(where: { $0 == "photo" || $0 == "photos" || $0 == "picture" || $0 == "pictures" }) {
            return true
        }
        return false
    }

    /// 判断用户是否明确指向「截图 / 截屏」。
    static func prefersScreenshots(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return screenshotKeywords.contains(where: { lower.contains($0) })
    }

    /// 纯 CPU 采样 16×16 缩略图内部像素，提取直观底色/色调标签（< 0.1ms，无后台 GPU 调用）。
    static func visualTone(of image: CGImage) -> String {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &pixels,
                  width: side,
                  height: side,
                  bitsPerComponent: 8,
                  bytesPerRow: side * 4,
                  space: cs,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return "彩色"
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

        var brightCount = 0
        var darkCount = 0
        var totalCount = 0
        var sumR = 0.0, sumG = 0.0, sumB = 0.0, sumLum = 0.0, sumSat = 0.0

        for y in 1..<(side - 1) {
            for x in 1..<(side - 1) {
                let offset = (y * side + x) * 4
                let r = Double(pixels[offset]) / 255.0
                let g = Double(pixels[offset + 1]) / 255.0
                let b = Double(pixels[offset + 2]) / 255.0
                let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                let hi = max(r, max(g, b))
                let lo = min(r, min(g, b))
                let sat = hi > 0.01 ? (hi - lo) / hi : 0.0

                if lum >= 0.82 && sat <= 0.18 { brightCount += 1 }
                if lum <= 0.22 { darkCount += 1 }
                sumR += r; sumG += g; sumB += b
                sumLum += lum; sumSat += sat
                totalCount += 1
            }
        }
        guard totalCount > 0 else { return "彩色" }
        let n = Double(totalCount)
        let brightRatio = Double(brightCount) / n
        let darkRatio = Double(darkCount) / n
        let avgR = sumR / n, avgG = sumG / n, avgB = sumB / n
        let avgLum = sumLum / n, avgSat = sumSat / n

        if brightRatio >= 0.50 || (avgLum >= 0.78 && avgSat <= 0.20) { return "浅白底" }
        if darkRatio >= 0.50 || avgLum <= 0.23 { return "深黑底" }
        if avgSat >= 0.18 {
            if avgR >= avgB + 0.08 && avgR >= avgG - 0.04 { return "暖色调" }
            if avgB >= avgR + 0.06 || avgG >= avgR + 0.06 { return "冷色调" }
            return "彩色"
        }
        return "灰底"
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private static func formatTimestamp(_ date: Date, now: Date) -> String {
        let cal = Calendar.current
        let delta = max(0, Int(now.timeIntervalSince(date)))
        let age: String
        if delta < 60 {
            age = "刚刚"
        } else if delta < 3600 {
            age = "\(delta / 60)分钟前"
        } else if delta < 86400 && cal.isDate(date, inSameDayAs: now) {
            age = "\(delta / 3600)小时前"
        } else {
            age = ""
        }
        let agePart = age.isEmpty ? "" : "（\(age)）"
        if cal.isDate(date, inSameDayAs: now) {
            return "今天 \(timeFormatter.string(from: date))\(agePart)"
        }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: now),
           cal.isDate(date, inSameDayAs: yesterday) {
            return "昨天 \(timeFormatter.string(from: date))"
        }
        return dateTimeFormatter.string(from: date)
    }

    /// 将提取到的相册最新条目格式化为简洁中文参照块。
    static func formatSummary(
        entries: [Entry],
        isLimited: Bool,
        preferScreenshots: Bool,
        now: Date = Date()
    ) -> String? {
        guard !entries.isEmpty else { return nil }
        var lines = [String]()
        lines.append("【本机相册最新图片参照（按真实时间从第1新往后排；先对照缩略图画面确认当前选图界面是「左上第1张最新」还是「最底行最右最新」，再动手勾选）】")
        if isLimited {
            lines.append("（注意：当前为「受限照片权限」，仅能读到已授权的部分图片；若刚截的新图不在下表，请以屏幕实际画面为准。）")
        }
        for entry in entries {
            let rankLabel = entry.rank > 0 ? "第\(entry.rank)新" : "较早最新截屏"
            let kindLabel = entry.isScreenshot ? "截屏" : "照片"
            let ts = formatTimestamp(entry.createdAt, now: now)
            let textPart: String
            if let snippet = entry.textSnippet, !snippet.isEmpty {
                textPart = " 画面文字：「\(snippet)」"
            } else {
                textPart = ""
            }
            lines.append("· \(rankLabel)：\(ts) [\(kindLabel)·\(entry.aspectLabel)·\(entry.tone)]\(textPart)")
        }
        if preferScreenshots {
            let rankedScreenshots = entries.filter { $0.isScreenshot }
            if let firstScreen = rankedScreenshots.first, firstScreen.rank > 1 {
                let labels = rankedScreenshots.prefix(3).map { $0.rank > 0 ? "第\($0.rank)新" : "补充截屏" }.joined(separator: "、")
                lines.append("（提示：相册最前面有普通照片，最新的截屏依次是「\(labels)」，请认准标记了[截屏]的项。）")
            }
        }
        return lines.joined(separator: "\n")
    }

    #if os(iOS)
    @MainActor private static var didRequestForegroundAuth = false

    /// 在小白助手处于前台空闲主页时预热一次相册只读授权，避免后续后台语音执行时无法弹出系统权限框。
    @MainActor static func requestAuthorizationInForegroundIfNeeded() {
        guard !didRequestForegroundAuth,
              UIApplication.shared.applicationState == .active else { return }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .notDetermined else {
            didRequestForegroundAuth = true
            return
        }
        didRequestForegroundAuth = true
        Task.detached(priority: .utility) {
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
    }

    /// 按需提取本机最新 6 张照片/截图的真实时间与缩略图特征（严格限时 <= 450ms，绝不阻塞主线程或下载云端原图）。
    static func contextualHint(forCommand command: String) async -> String? {
        guard requestsPhotoContext(command) else { return nil }
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            let isForeground = await MainActor.run { UIApplication.shared.applicationState == .active }
            status = await requestAuthorizationBounded(timeoutSeconds: isForeground ? 6.0 : 0.25)
        }
        guard status == .authorized || status == .limited else { return nil }
        let isLimited = (status == .limited)
        let wantScreenshots = prefersScreenshots(command)

        return await withTaskGroup(of: String?.self) { group in
            group.addTask {
                await Task.detached(priority: .userInitiated) {
                    let entries = fetchRecentEntries(maxOverall: 6, ensureScreenshots: wantScreenshots ? 2 : 0)
                    return formatSummary(
                        entries: entries,
                        isLimited: isLimited,
                        preferScreenshots: wantScreenshots
                    )
                }.value
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(450))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func requestAuthorizationBounded(timeoutSeconds: Double) async -> PHAuthorizationStatus {
        await withTaskGroup(of: PHAuthorizationStatus?.self) { group in
            group.addTask {
                await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result ?? PHPhotoLibrary.authorizationStatus(for: .readWrite)
        }
    }

    private static func fetchRecentEntries(maxOverall: Int, ensureScreenshots: Int) -> [Entry] {
        let startUptime = ProcessInfo.processInfo.systemUptime
        let ocrBudgetSeconds = 0.30

        let fetchOpts = PHFetchOptions()
        fetchOpts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        fetchOpts.fetchLimit = max(1, maxOverall)
        fetchOpts.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]

        let result = PHAsset.fetchAssets(with: .image, options: fetchOpts)
        guard result.count > 0 else { return [] }

        let manager = PHImageManager.default()
        var entries = [Entry]()
        var seenIDs = Set<String>()
        var screenshotCount = 0

        for idx in 0..<result.count {
            if Task.isCancelled { break }
            let asset = result.object(at: idx)
            seenIDs.insert(asset.localIdentifier)
            let isScreen = asset.mediaSubtypes.contains(.photoScreenshot)
            if isScreen { screenshotCount += 1 }
            let allowOCR = (ProcessInfo.processInfo.systemUptime - startUptime) < ocrBudgetSeconds
            let entry = buildEntry(from: asset, rank: idx + 1, manager: manager, allowOCR: allowOCR)
            entries.append(entry)
        }

        if ensureScreenshots > screenshotCount && !Task.isCancelled {
            let needed = ensureScreenshots - screenshotCount
            let screenOpts = PHFetchOptions()
            screenOpts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            screenOpts.predicate = NSPredicate(
                format: "(mediaSubtypes & %d) != 0",
                PHAssetMediaSubtype.photoScreenshot.rawValue
            )
            screenOpts.fetchLimit = maxOverall + needed + 2
            let screens = PHAsset.fetchAssets(with: .image, options: screenOpts)
            var added = 0
            for idx in 0..<screens.count where added < needed {
                if Task.isCancelled { break }
                let asset = screens.object(at: idx)
                guard !seenIDs.contains(asset.localIdentifier) else { continue }
                seenIDs.insert(asset.localIdentifier)
                let allowOCR = (ProcessInfo.processInfo.systemUptime - startUptime) < ocrBudgetSeconds
                entries.append(buildEntry(from: asset, rank: 0, manager: manager, allowOCR: allowOCR))
                added += 1
            }
        }
        return entries
    }

    private static func buildEntry(
        from asset: PHAsset,
        rank: Int,
        manager: PHImageManager,
        allowOCR: Bool
    ) -> Entry {
        let created = asset.creationDate ?? Date.distantPast
        let isScreen = asset.mediaSubtypes.contains(.photoScreenshot)
        var tone = "彩色"
        var snippet: String? = nil

        autoreleasepool {
            if let cg = loadLocalThumbnail(for: asset, manager: manager) {
                tone = visualTone(of: cg)
                if allowOCR {
                    snippet = ScreenOCR.thumbnailSnippet(in: cg)
                }
            }
        }
        return Entry(
            rank: rank,
            createdAt: created,
            isScreenshot: isScreen,
            width: asset.pixelWidth,
            height: asset.pixelHeight,
            tone: tone,
            textSnippet: snippet
        )
    }

    private static func loadLocalThumbnail(for asset: PHAsset, manager: PHImageManager) -> CGImage? {
        let target = CGSize(width: 384, height: 384)
        let opts = PHImageRequestOptions()
        opts.isSynchronous = true
        opts.isNetworkAccessAllowed = false
        opts.resizeMode = .fast
        opts.deliveryMode = .highQualityFormat

        var loaded: CGImage? = nil
        manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFit, options: opts) { image, _ in
            loaded = image?.cgImage
        }
        if loaded == nil {
            let fastOpts = PHImageRequestOptions()
            fastOpts.isSynchronous = true
            fastOpts.isNetworkAccessAllowed = false
            fastOpts.resizeMode = .fast
            fastOpts.deliveryMode = .fastFormat
            manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFit, options: fastOpts) { image, _ in
                loaded = image?.cgImage
            }
        }
        return loaded
    }
    #else
    @MainActor static func requestAuthorizationInForegroundIfNeeded() {}
    static func contextualHint(forCommand command: String) async -> String? { nil }
    #endif
}
