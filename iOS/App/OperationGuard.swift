import CoreGraphics
import Foundation

/// 单次语音任务的操作守卫：纯代码追踪画面停滞、来回兜圈、点偏位置、重复输入与连续失败。
/// 每次新任务创建新实例，不跨任务污染。
struct OperationGuard: Sendable {
    struct Cycle: Equatable, Sendable {
        let period: Int
        let rounds: Int
    }

    struct StepReport: Equatable, Sendable {
        var warnings: [String] = []
        var shouldCloseout: Bool = false
        var closeoutReason: String? = nil
        /// 上一步是 tap 且画面未变化时，记录归一化坐标（0...1），供下一帧绘制红圈回显。
        var missedTap: CGPoint? = nil
        /// 是否需要临时抬升当前模型的思考档位（none -> low）。
        var triggeredBoost: Bool = false
        var newViewport = false
        /// 本步滚动后是否处于本轮同列表已浏览过的区间或历史视口内。
        var revisitedViewport = false
        /// 当前同列表连续重叠无漏行覆盖的总步数跨度（scrollContiguous 为 true 时 > 0）。
        var contiguousScrollSpan: Int = 0
    }

    /// 连续操作无效果的提醒/叫停阶梯。
    static let noEffectWarn1 = 2
    static let noEffectWarn2 = 4
    static let noEffectStop = 6

    /// 连续工具失败的提醒/叫停阶梯。
    static let failureWarn = 3
    static let failureStop = 6

    /// 回到同一历史页面的提醒/叫停阶梯。
    static let sameStateWarn = 3
    static let sameStateStop = 6

    /// 兜圈（A↔B 或 A→B→C）的提醒/叫停轮数。
    static let cycleWarnRounds = 2
    static let cycleStopRounds = 3

    /// 同页面重复执行同类动作离开并回弹的提醒/叫停次数（专治相机等动态取景画面绕过 A↔B 兜圈检测）。
    static let bounceWarnCount = 2
    static let bounceStopCount = 3

    /// 同一列表/分栏内连续方向折返滚动（up↔down 或 left↔right）且无点击/记录进展的提醒与截停阶梯：
    /// 第 1 次掉头当场提示若已覆盖两端直接汇报（同时允许继续单向回滑点控件，点击即清零）；空手第 2 次掉头直接截停收口。
    static let scrollReversalWarn = 1
    static let scrollReversalStop = 2

    /// 同一坐标邻域（<=4.8% 屏幕跨度）且落点局部像素无变化时的提醒/叫停次数（专治背景有动效但手指一直戳同一死区）。
    static let sameSpotTapWarn = 2
    static let sameSpotTapStop = 4

    /// 会改变屏幕状态的动作集合（reply/wait/confirm/ignore 等不计入“动作无效果”）。
    static let screenActionNames: Set<String> = [
        "tap", "scroll", "drag", "long_press", "pinch", "type_text", "open_app", "open_url", "press",
    ]

    let maxSteps: Int
    private(set) var unchangedCount = 0
    private(set) var consecutiveFailures = 0
    /// 守卫检测到折返、点偏、兜圈或重试时开启 2 步破局深度思考窗口；连续 2 步正常推进后自动回落至默认低延迟档位。
    private(set) var boostLatched = false
    private(set) var boostRemainingSteps = 0
    private(set) var lastMissedTap: CGPoint? = nil
    private(set) var shouldCloseout = false
    private(set) var closeoutReason: String? = nil

    private var uniqueStates = [[UInt8]]()
    private var stateVisits = [Int: Int]()
    private var stateTrail = [Int]()
    private var currentStateID: Int? = nil
    private var stateActionDepartures = [String: Int]()
    private var bouncedBackKeys = Set<String>()
    private var typedCounts = [String: Int]()
    private enum ScrollAxis: Equatable, Sendable {
        case vertical
        case horizontal
    }

    private(set) var keyboardLikelyVisible = false
    private(set) var viewportEpoch = 0
    private(set) var oscillatingScrolls = 0
    private(set) var scrollReversals = 0
    private var lastScroll: (axis: ScrollAxis, positive: Bool, crossCoord: Double)? = nil
    private(set) var scrollCursor = 0
    private(set) var scrollMinCursor = 0
    private(set) var scrollMaxCursor = 0
    private(set) var scrollContiguous = true
    private(set) var sameSpotStaticTaps = 0
    private var lastStaticTapPoint: CGPoint? = nil
    private var multiTapChainCount = 0
    private(set) var touchRefreshRecoveries = 0
    private(set) var touchRefreshArmed = true
    private struct BlockedScrollBoundary: Sendable {
        let bucket: String
        let outline: [UInt8]
    }

    private(set) var consecutiveUnseenBacks = 0
    private var blockedScroll: BlockedScrollBoundary? = nil
    private var recentViewports = [[UInt8]]()
    private var explored = [String: Int]()
    private var excursion: (parent: Int, detail: Int, fresh: Bool)?

    private static let maxTrailLength = 24

    init(maxSteps: Int = 500) {
        self.maxSteps = max(6, maxSteps)
    }

    /// 若同一画面下上一步已确认该方向 `scroll` 触底/触顶无变化，本地 `0ms` 直接拦截同方向重复空滑。
    func blockedScrollReason(bucket: String?, currentOutline: [UInt8]) -> String? {
        guard let blocked = blockedScroll, let bucket, !bucket.isEmpty, blocked.bucket == bucket else { return nil }
        guard !currentOutline.isEmpty, Self.screensSimilar(blocked.outline, currentOutline) else { return nil }
        return "未再重复空滑：上一步向该方向滑动后列表已确认到达尽头（触底或触顶，无更多新内容）。请直接基于已看到的内容点击操作、换其他入口，或调用 reply 如实汇报。"
    }
    /// 记录任务开始时的初始画面，便于后续识别“兜圈回到起点”。
    mutating func observeInitialScreen(_ outline: [UInt8]) {
        guard !outline.isEmpty, uniqueStates.isEmpty else { return }
        uniqueStates.append(outline)
        recentViewports = [outline]
        stateVisits[0] = 1
        stateTrail.append(0)
        currentStateID = 0
    }

    /// 每步工具执行完毕且等待画面稳定后调用，输出中文纠偏建议、红圈坐标和是否升档思考。
    /// `actionBucket` 将手势按实际移动方向或点击分区细分，避免把同一页面上不同方向/不同位置的合理探索误判成重复死循环。
    mutating func recordStep(
        actionName: String,
        actionBucket: String? = nil,
        tapPoint: CGPoint? = nil,
        tapSiteStatic: Bool = false,
        dragLine: (x1: Double, y1: Double, x2: Double, y2: Double)? = nil,
        typedText: String? = nil,
        confirmedRecord: Bool = false,
        toolSucceeded: Bool,
        screenChanged: Bool,
        afterOutline: [UInt8]
    ) -> StepReport {
        var report = StepReport()

        func triggerBoost() {
            boostRemainingSteps = 2
            boostLatched = true
            report.triggeredBoost = true
        }

        func settleBoostWindow() {
            if !report.triggeredBoost,
               toolSucceeded,
               screenChanged,
               report.warnings.isEmpty,
               !repeatedDeadSpotTap,
               !report.revisitedViewport,
               boostRemainingSteps > 0 {
                boostRemainingSteps -= 1
                boostLatched = boostRemainingSteps > 0
            }
        }

        if confirmedRecord {
            boostRemainingSteps = 0
            boostLatched = false
            scrollReversals = 0
            lastScroll = nil
            scrollCursor = 0
            scrollMinCursor = 0
            scrollMaxCursor = 0
            scrollContiguous = true
            oscillatingScrolls = 0
            sameSpotStaticTaps = 0
            lastStaticTapPoint = nil
        }

        if actionBucket == "taps:chain", toolSucceeded {
            multiTapChainCount += 1
            if multiTapChainCount >= 2 {
                triggerBoost()
            }
        }

        // 1. 连续工具执行失败检测
        if !toolSucceeded {
            consecutiveFailures += 1
            triggerBoost()
            if consecutiveFailures >= Self.failureStop {
                shouldCloseout = true
                closeoutReason = "连续多次操作执行失败"
                report.shouldCloseout = true
                report.closeoutReason = closeoutReason
            } else if consecutiveFailures >= Self.failureWarn {
                report.warnings.append(
                    "已连续 \(consecutiveFailures) 次操作失败，请核对坐标或参数，换一种操作方式，或用 reply 向机主说明当前情况。"
                )
            }
        } else {
            consecutiveFailures = 0
        }

        // 2. 重复输入同一关键词检测与软键盘状态标记
        if actionName == "type_text", toolSucceeded {
            keyboardLikelyVisible = true
            if let raw = typedText?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                let count = (typedCounts[raw] ?? 0) + 1
                typedCounts[raw] = count
                if count >= 2 {
                    triggerBoost()
                    report.warnings.append(
                        "你已经第 \(count) 次输入「\(raw)」，重复输入相同内容不会产生新结果。建议换个关键词、尝试其他入口，或直接用 reply 如实汇报。"
                    )
                }
            }
        } else if toolSucceeded {
            if actionName == "open_app" || actionName == "open_url" {
                keyboardLikelyVisible = false
            } else if actionName == "press",
                      let bucket = actionBucket,
                      ["press:return", "press:home", "press:back", "press:app_switcher", "press:search", "press:lock"].contains(bucket) {
                keyboardLikelyVisible = false
            } else if actionName == "scroll", screenChanged {
                keyboardLikelyVisible = false
            }
        }

        // 3. 点偏红圈与同位死区连点/长按记录（不仅捕捉完全静止帧，也能揪出页面别处有横幅/动效但手指一直按在同一死区的情况）
        let isPointPress = actionName == "tap" || actionName == "long_press"
        var repeatedDeadSpotTap = false
        if isPointPress, toolSucceeded, let tapPoint {
            if !screenChanged || tapSiteStatic {
                if let prev = lastStaticTapPoint, hypot(tapPoint.x - prev.x, tapPoint.y - prev.y) <= 0.048 {
                    sameSpotStaticTaps += 1
                } else {
                    sameSpotStaticTaps = 1
                }
                lastStaticTapPoint = tapPoint
                if screenChanged && sameSpotStaticTaps >= Self.sameSpotTapWarn {
                    repeatedDeadSpotTap = true
                }
            } else {
                sameSpotStaticTaps = 0
                lastStaticTapPoint = nil
                if touchRefreshRecoveries < 2 { touchRefreshArmed = true }
            }
        } else if toolSucceeded, screenChanged {
            sameSpotStaticTaps = 0
            lastStaticTapPoint = nil
            if ["scroll", "drag", "pinch"].contains(actionName), touchRefreshRecoveries < 2 {
                touchRefreshArmed = true
            }
        }

        if isPointPress, toolSucceeded, (!screenChanged || repeatedDeadSpotTap), let tapPoint {
            lastMissedTap = tapPoint
            report.missedTap = tapPoint
            let pressWord = actionName == "long_press" ? "长按" : "点击"
            if keyboardLikelyVisible, tapPoint.y >= 0.50 {
                report.warnings.append(
                    "刚完成文字输入，屏幕下半部可能受软键盘遮挡。若需提交请调用 press(button=\"return\") 或点键盘右下角确认键；若需浏览下方列表，请传入上半屏坐标 scroll(direction=\"down\", amount=\"half\", x=500, y=300) 滑动列表收起键盘。"
                )
            }
            if repeatedDeadSpotTap {
                triggerBoost()
                if sameSpotStaticTaps >= Self.sameSpotTapStop {
                    shouldCloseout = true
                    closeoutReason = "在同一无效坐标反复连续\(pressWord)无响应"
                    report.shouldCloseout = true
                    report.closeoutReason = closeoutReason
                    return report
                } else {
                    let mx = Int((tapPoint.x * 1000).rounded())
                    let my = Int((tapPoint.y * 1000).rounded())
                    report.warnings.append(
                        "已连续 \(sameSpotStaticTaps) 次\(pressWord) (\(mx), \(my)) 附近，但该落点周围画面毫无变化（其他区域的微动来自通知横幅、计时器或背景动效）。请不要再重复点击该位置，立即改用页面顶部搜索框或换其他导航入口推进。"
                    )
                }
            }
        } else {
            lastMissedTap = nil
        }

        // 4. 画面停滞 / 兜圈检测（仅针对会改变屏幕的操作）
        guard Self.screenActionNames.contains(actionName) else {
            return report
        }

        if !screenChanged {
            if actionName == "scroll", toolSucceeded, let bucket = actionBucket, !bucket.isEmpty, !afterOutline.isEmpty {
                blockedScroll = BlockedScrollBoundary(bucket: bucket, outline: afterOutline)
            }
            unchangedCount += 1
            if unchangedCount >= Self.noEffectWarn1 {
                triggerBoost()
            }
            if unchangedCount >= Self.noEffectStop {
                shouldCloseout = true
                closeoutReason = "连续 \(unchangedCount) 次操作后画面均无变化"
                report.shouldCloseout = true
                report.closeoutReason = closeoutReason
            } else if unchangedCount >= Self.noEffectWarn2 {
                report.warnings.append(
                    "已连续 \(unchangedCount) 次操作后画面无变化。当前入口无法响应，请立即停止在同一行或同一区域尝试，改点首页/顶部搜索框直接搜索目标功能，或直接向机主如实汇报目前已查明的信息。"
                )
            } else if unchangedCount >= Self.noEffectWarn1 {
                let extra = actionName == "scroll"
                    ? "可能当前页面无需滚动或已到尽头，如需滑分栏请传入分栏内 x 坐标，否则请直接点击或换入口。"
                    : "若红圈已在目标控件上仍点不动，请不要再继续点同一行/同一图标，立即改用页面顶部搜索框搜功能名称或换其他导航入口。"
                report.warnings.append(
                    "连续 \(unchangedCount) 次操作后画面无变化。\(extra)"
                )
            }
            consecutiveUnseenBacks = 0
            return report
        }

        // 画面有变化：清零连续无效果计数，检查是否到达新页面还是在兜圈/同页动作回弹
        unchangedCount = 0
        blockedScroll = nil
        guard !afterOutline.isEmpty else { return report }

        let beforeID = currentStateID
        let scrolling = actionName == "scroll"
        var justReversedScroll = false
        var geometryRevisited = false
        if toolSucceeded {
            if scrolling {
                if !confirmedRecord, let sample = Self.resolveScrollSample(dragLine: dragLine, actionBucket: actionBucket) {
                    if let prev = lastScroll,
                       prev.axis == sample.axis,
                       abs(prev.crossCoord - sample.crossCoord) <= 0.25 {
                        if prev.positive != sample.positive {
                            scrollReversals += 1
                            justReversedScroll = true
                            triggerBoost()
                        }
                    } else {
                        scrollReversals = 0
                        scrollCursor = 0
                        scrollMinCursor = 0
                        scrollMaxCursor = 0
                        scrollContiguous = true
                    }
                    if !sample.contiguous {
                        scrollContiguous = false
                    }
                    let delta = (sample.contiguous ? 1 : 2) * (sample.positive ? 1 : -1)
                    let nextCursor = scrollCursor + delta
                    let insideCovered = scrollContiguous && nextCursor >= scrollMinCursor && nextCursor <= scrollMaxCursor
                    scrollCursor = nextCursor
                    scrollMinCursor = min(scrollMinCursor, nextCursor)
                    scrollMaxCursor = max(scrollMaxCursor, nextCursor)
                    if insideCovered {
                        geometryRevisited = true
                    }
                    if scrollContiguous {
                        report.contiguousScrollSpan = scrollMaxCursor - scrollMinCursor
                    }
                    lastScroll = (sample.axis, sample.positive, sample.crossCoord)
                }
            } else {
                scrollReversals = 0
                lastScroll = nil
                scrollCursor = 0
                scrollMinCursor = 0
                scrollMaxCursor = 0
                scrollContiguous = true
            }
        }
        let hardReversalStop = scrolling && scrollReversals >= Self.scrollReversalStop
        let substantial = beforeID.map { ScreenPatch.substantialScrollChange(uniqueStates[$0], afterOutline) } ?? false
        if toolSucceeded, !scrolling || substantial {
            let known = recentViewports.firstIndex {
                scrolling ? !ScreenPatch.substantialScrollChange($0, afterOutline) : Self.screensSimilar($0, afterOutline)
            }
            if let known { recentViewports.remove(at: known) }
            recentViewports.append(afterOutline)
            if recentViewports.count > 20 { recentViewports.removeFirst() }
            if scrolling && (known != nil || geometryRevisited) {
                report.revisitedViewport = true
            }
            report.newViewport = (known == nil) && !geometryRevisited && !hardReversalStop && !repeatedDeadSpotTap
            if scrolling && !hardReversalStop {
                if report.newViewport {
                    viewportEpoch += 1
                    oscillatingScrolls = 0
                } else {
                    oscillatingScrolls += 1
                    if oscillatingScrolls >= 4 {
                        triggerBoost()
                        report.warnings.append("已滑回刚才看过的画面。若目标范围两头都已看过仍未出现你要找的标题或内容，直接调用 reply 如实告诉机主即可；若还需去别处查找再换入口。")
                    }
                    if oscillatingScrolls >= 6 {
                        shouldCloseout = true
                        closeoutReason = "反复滚动未发现新内容"
                        report.shouldCloseout = true
                        report.closeoutReason = closeoutReason
                    }
                }
            }
        }
        if toolSucceeded, scrolling, scrollReversals >= Self.scrollReversalWarn {
            if scrollReversals >= Self.scrollReversalStop {
                triggerBoost()
                shouldCloseout = true
                closeoutReason = "在同一列表区间反复往返滚动未找到目标"
                report.shouldCloseout = true
                report.closeoutReason = closeoutReason
                return report
            } else if justReversedScroll || report.revisitedViewport {
                if justReversedScroll {
                    triggerBoost()
                }
                if report.warnings.isEmpty {
                    let spanNote = report.contiguousScrollSpan > 0
                        ? "（此前连续 \(report.contiguousScrollSpan) 步滑动相邻画面均有重叠、中间无漏行）"
                        : ""
                    report.warnings.append(
                        "当前正在回看刚才已浏览过的列表区间\(spanNote)：若此前已浏览到目标范围的另一端且未出现你要找的标题或条目，说明该范围内确实没有，请直接调用 reply 如实告知；若目标控件已在画面中请直接点击。"
                    )
                }
            }
        }
        let afterID: Int
        var isRevisit = false
        var visits = 1

        if let existingID = matchState(afterOutline) {
            afterID = existingID
            // 仅当从其他页面离开后“又退回/跳回”该历史页面时才计为 revisit（同页面内按计算器、填表单、勾选开关的局部更新属于正常推进，不误报兜圈！）
            if let beforeID, existingID != beforeID {
                isRevisit = true
                visits = (stateVisits[existingID] ?? 1) + 1
                stateVisits[existingID] = visits
                if stateTrail.last != existingID {
                    stateTrail.append(existingID)
                    if stateTrail.count > Self.maxTrailLength { stateTrail.removeFirst() }
                }
            } else {
                // 同页面局部更新（existingID == beforeID）：同步刷新基准轮廓，确保连续小改动累计后也能跟上最新画面
                uniqueStates[existingID] = afterOutline
                visits = stateVisits[existingID] ?? 1
            }
        } else {
            // 到达全新页面：正常进展
            // Stable IDs for the duration of a bounded run (at most 501 outlines).
            afterID = uniqueStates.count
            uniqueStates.append(afterOutline)
            stateVisits[afterID] = 1
            stateTrail.append(afterID)
            if stateTrail.count > Self.maxTrailLength { stateTrail.removeFirst() }
        }
        currentStateID = afterID
        if let beforeID, beforeID != afterID {
            keyboardLikelyVisible = false
        }
        if toolSucceeded, actionBucket == "press:back", beforeID != afterID, !isRevisit {
            consecutiveUnseenBacks += 1
            if consecutiveUnseenBacks >= 2 {
                triggerBoost()
                report.warnings.append(
                    "连续 \(consecutiveUnseenBacks) 次 press(back)（左边缘右滑）均滑向了此前未见过的新画面而非退回原页面：若当前处于全屏图片/视频预览或横向画廊，右滑只会翻看上一张内容，请改用 tap 轻点画面正中心 (500, 500)、向下拉动，或点左上角关闭图标退出预览。"
                )
            }
        } else if Self.screenActionNames.contains(actionName) {
            consecutiveUnseenBacks = 0
        }

        // Treat a new row and its immediate return as one exploration, even
        // when the detail template is visually identical across rows.
        let previous = excursion
        excursion = nil
        var exempt = scrolling && substantial && !hardReversalStop
        if let previous, beforeID == previous.detail, afterID == previous.parent {
            exempt = previous.fresh
        } else if actionName == "tap", actionBucket != "taps:chain", toolSucceeded, let point = tapPoint, let beforeID, beforeID != afterID {
            let slot = min(11, max(0, Int(point.y * 12))) * 6 + min(5, max(0, Int(point.x * 6)))
            let key = "\(beforeID):\(viewportEpoch):\(slot)"
            explored[key, default: 0] += 1
            let count = explored[key] ?? 1
            exempt = count == 1
            excursion = (beforeID, afterID, exempt)
            if count >= 3 {
                shouldCloseout = true
                closeoutReason = "反复进入同一视口的同一位置"
                report.shouldCloseout = true
                report.closeoutReason = closeoutReason
                return report
            }
        }
        if exempt {
            if isRevisit { stateVisits[afterID] = max(1, visits - 1) }
            stateTrail = [afterID]
            settleBoostWindow()
            return report
        }

        // 同页面重复同方向/同分区动作跳离并回弹检测（既能揪出实时相机取景等 A-X->B1-Y->A-X->B2 错误手势，又不会把列表内连续同方向删卡/滚动因粗轮廓偶发相似误判成回弹）
        if let beforeID, beforeID != afterID {
            let bucket = actionBucket ?? actionName
            if isRevisit {
                let prefix = "\(afterID):"
                for existingKey in stateActionDepartures.keys where existingKey.hasPrefix(prefix) {
                    let leaveBucket = String(existingKey.dropFirst(prefix.count))
                    if leaveBucket != bucket {
                        bouncedBackKeys.insert(existingKey)
                    }
                }
            }
            let key = "\(beforeID):\(bucket)"
            if stateActionDepartures[key] == nil {
                stateActionDepartures[key] = 1
            } else if bouncedBackKeys.remove(key) != nil {
                let departCount = (stateActionDepartures[key] ?? 1) + 1
                stateActionDepartures[key] = departCount
                if departCount >= Self.bounceStopCount {
                    triggerBoost()
                    shouldCloseout = true
                    closeoutReason = "在同一页面反复执行相同方向的 \(actionName) 导致来回跳离（已重复 \(departCount) 次）"
                    report.shouldCloseout = true
                    report.closeoutReason = closeoutReason
                    return report
                } else if departCount >= Self.bounceWarnCount {
                    triggerBoost()
                    report.warnings.append(
                        "在同一页面第 \(departCount) 次以相同方向/区域执行 \(actionName) 后跳离并退回原页，说明该起手位置或方向触发了其他跳转，建议调整起手区域或改用其他操作方式。"
                    )
                }
            }
        }

        if isRevisit {
            if let cycle = Self.detectCycle(in: stateTrail), cycle.rounds >= Self.cycleWarnRounds {
                triggerBoost()
                if cycle.rounds >= Self.cycleStopRounds {
                    shouldCloseout = true
                    closeoutReason = "在相同的 \(cycle.period) 个页面之间反复兜圈（已循环 \(cycle.rounds) 轮）"
                    report.shouldCloseout = true
                    report.closeoutReason = closeoutReason
                } else {
                    report.warnings.append(
                        "检测到正在相同的 \(cycle.period) 个页面之间来回兜圈（已循环 \(cycle.rounds) 轮），建议改用搜索框、换其他入口，或直接汇报目前已查到的结果。"
                    )
                }
            } else if visits >= Self.sameStateStop {
                triggerBoost()
                shouldCloseout = true
                closeoutReason = "已第 \(visits) 次回到同一个页面且没有新进展"
                report.shouldCloseout = true
                report.closeoutReason = closeoutReason
            } else if visits >= Self.sameStateWarn {
                triggerBoost()
                report.warnings.append(
                    "已第 \(visits) 次回到同一页面，若当前路径未找到目标，建议换其他入口或直接汇报目前已查到的信息。"
                )
            }
        }

        settleBoostWindow()
        return report
    }

    /// 用户中途温和插话补充新指引时，重置当前卡壳/红圈/回弹计数，给模型重新破局的空间。
    mutating func resetStuckForSteer() {
        boostRemainingSteps = 0
        boostLatched = false
        unchangedCount = 0
        consecutiveFailures = 0
        lastMissedTap = nil
        keyboardLikelyVisible = false
        stateActionDepartures.removeAll()
        bouncedBackKeys.removeAll()
        oscillatingScrolls = 0
        scrollReversals = 0
        lastScroll = nil
        scrollCursor = 0
        scrollMinCursor = 0
        scrollMaxCursor = 0
        scrollContiguous = true
        sameSpotStaticTaps = 0
        lastStaticTapPoint = nil
        multiTapChainCount = 0
        touchRefreshRecoveries = 0
        touchRefreshArmed = true
        consecutiveUnseenBacks = 0
        blockedScroll = nil
        excursion = nil
        explored.removeAll()
        shouldCloseout = false
        closeoutReason = nil
    }

    /// 连续 2 次触控手势无有效响应且当前允许尝试底层 `UniversalHidService` 热重连。
    func shouldAttemptTouchRefresh(for actionName: String) -> Bool {
        let isTouchGesture = ["tap", "long_press", "scroll", "drag", "pinch"].contains(actionName)
        guard isTouchGesture, touchRefreshArmed, touchRefreshRecoveries < 2 else { return false }
        return unchangedCount >= 2 || sameSpotStaticTaps >= 2
    }

    /// 底层触控通道热重连成功后调用：撤回把当前控件误判为“死区禁止再点”的警告，将连续计数回退 1 步，
    /// 允许模型在刚修好的触控通道上对原控件正中心验证重试一次（若重试仍无变化则不再触发重连，立即按常规死区升级）。
    mutating func noteTouchChannelRefreshed(for actionName: String, existingWarnings: [String]) -> [String] {
        touchRefreshRecoveries += 1
        touchRefreshArmed = false
        if actionName == "tap" || actionName == "long_press" {
            sameSpotStaticTaps = min(sameSpotStaticTaps, 1)
        }
        unchangedCount = min(unchangedCount, 1)
        var kept = existingWarnings.filter {
            !$0.contains("不要再重复点击该位置") && !$0.contains("不要再继续点同一行") && !$0.contains("连续")
        }
        kept.append("刚才连续触控未产生响应，系统已自动重连并校准底层触控通道：若红圈已在目标控件正中心，可直接在该控件正中心重试一次；若红圈偏在控件外则微调至正中心。")
        return kept
    }

    /// 本步请求模型前调用：若已触发轻度思考锁存，保持返回 true（维持前缀 KV 缓存命中并保证跨多屏推理不断电）。
    mutating func consumeBoost() -> Bool {
        boostLatched
    }

    func progressCheck(turn: Int) -> String? {
        guard turn > 0, turn.isMultiple(of: 20) else { return nil }
        return "【阶段自查】核对机主目标、已采集数据与当前位置，按需继续推进或完成交付。"
    }

    static func screensSimilar(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard !a.isEmpty, a.count == b.count else { return false }
        var diffCells = 0
        for (x, y) in zip(a, b) where abs(Int(x) - Int(y)) > 18 {
            diffCells += 1
            if diffCells >= 45 { return false }
        }
        return true
    }

    /// 根据手势几何轨迹或点击区域生成通用分桶标识（不绑任何具体机型或 App，纯几何方位划分）。
    static func geometricBucket(actionName: String, tapPoint: CGPoint? = nil, dragLine: (x1: Double, y1: Double, x2: Double, y2: Double)? = nil, buttonName: String? = nil) -> String {
        if let line = dragLine {
            let dx = line.x2 - line.x1
            let dy = line.y2 - line.y1
            if abs(dy) >= abs(dx) {
                let dir = dy >= 0 ? "down" : "up"
                let zone = line.y1 <= 0.12 ? "top" : (line.y1 >= 0.78 ? "bottom" : "mid")
                return "\(actionName):\(dir):\(zone)"
            } else {
                // 水平滑动按纵向高度三段（上/中/下）分桶，防止起手 x 在卡片右边框附近轻微波动（如 800 vs 820）被拆成两个桶漏报
                let dir = dx >= 0 ? "right" : "left"
                let vBand = line.y1 <= 0.25 ? "upper" : (line.y1 >= 0.75 ? "lower" : "middle")
                return "\(actionName):\(dir):\(vBand)"
            }
        }
        if actionName == "tap" || actionName == "long_press", let p = tapPoint {
            let col = min(max(Int(p.x * 3), 0), 2)
            let row = min(max(Int(p.y * 4), 0), 3)
            return "\(actionName):\(col)x\(row)"
        }
        if actionName == "press", let btn = buttonName, !btn.isEmpty {
            return "press:\(btn)"
        }
        return actionName
    }

    /// 检测轨迹末尾是否在 2~3 个页面之间来回兜圈（如 A B A B 为 period=2, rounds=2）。
    static func detectCycle(in trail: [Int], maxPeriod: Int = 3) -> Cycle? {
        var best: Cycle? = nil
        guard maxPeriod >= 2 else { return nil }
        for period in 2...maxPeriod {
            guard trail.count >= period * 2 else { continue }
            let window = trail.suffix(period)
            guard Set(window).count == period else { continue }
            var length = period
            var index = trail.count - 1
            while index - period >= 0 && trail[index] == trail[index - period] {
                length += 1
                index -= 1
            }
            let rounds = length / period
            if rounds >= 2 {
                if let current = best {
                    if rounds > current.rounds || (rounds == current.rounds && period > current.period) {
                        best = Cycle(period: period, rounds: rounds)
                    }
                } else {
                    best = Cycle(period: period, rounds: rounds)
                }
            }
        }
        return best
    }

    private static func resolveScrollSample(
        dragLine: (x1: Double, y1: Double, x2: Double, y2: Double)?,
        actionBucket: String?
    ) -> (axis: ScrollAxis, positive: Bool, crossCoord: Double, contiguous: Bool)? {
        if let line = dragLine {
            let dx = line.x2 - line.x1
            let dy = line.y2 - line.y1
            if abs(dy) >= abs(dx) {
                return (.vertical, dy >= 0, (line.x1 + line.x2) * 0.5, abs(dy) <= 0.70)
            } else {
                return (.horizontal, dx >= 0, (line.y1 + line.y2) * 0.5, abs(dx) <= 0.70)
            }
        }
        guard let bucket = actionBucket else { return nil }
        if bucket.contains(":up") { return (.vertical, false, 0.5, true) }
        if bucket.contains(":down") { return (.vertical, true, 0.5, true) }
        if bucket.contains(":left") { return (.horizontal, false, 0.5, true) }
        if bucket.contains(":right") { return (.horizontal, true, 0.5, true) }
        return nil
    }

    private func matchState(_ outline: [UInt8]) -> Int? {
        for (index, known) in uniqueStates.enumerated() where Self.screensSimilar(known, outline) {
            return index
        }
        return nil
    }
}
