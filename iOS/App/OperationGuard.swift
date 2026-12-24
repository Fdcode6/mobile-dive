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
        /// 是否需要临时抬升大脑思考档位（minimal -> low）。
        var triggeredBoost: Bool = false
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

    /// 触发卡壳后强制使用更高思考档位的步数（参考 Mika ModelRouter.TROUBLE_STEPS）。
    static let troubleBoostSteps = 2

    /// 会改变屏幕状态的动作集合（reply/wait/confirm/ignore 等不计入“动作无效果”）。
    static let screenActionNames: Set<String> = [
        "tap", "scroll", "drag", "long_press", "pinch", "type_text", "open_app", "press",
    ]

    let maxSteps: Int
    private(set) var unchangedCount = 0
    private(set) var consecutiveFailures = 0
    private(set) var boostTurnsLeft = 0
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
    private var midwayHalfWarned = false
    private var midwayLateWarned = false

    private static let maxStoredStates = 32
    private static let maxTrailLength = 24

    init(maxSteps: Int = 28) {
        self.maxSteps = max(6, maxSteps)
    }

    /// 记录任务开始时的初始画面，便于后续识别“兜圈回到起点”。
    mutating func observeInitialScreen(_ outline: [UInt8]) {
        guard !outline.isEmpty, uniqueStates.isEmpty else { return }
        uniqueStates.append(outline)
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
        typedText: String? = nil,
        toolSucceeded: Bool,
        screenChanged: Bool,
        afterOutline: [UInt8]
    ) -> StepReport {
        var report = StepReport()

        func triggerBoost() {
            boostTurnsLeft = max(boostTurnsLeft, Self.troubleBoostSteps)
            report.triggeredBoost = true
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
                    "已连续 \(consecutiveFailures) 次操作失败。请检查坐标或参数是否正确，尝试换一种操作方式，或直接向用户说明当前无法完成的原因。"
                )
            }
        } else {
            consecutiveFailures = 0
        }

        // 2. 重复输入同一关键词检测
        if actionName == "type_text", toolSucceeded,
           let raw = typedText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            let count = (typedCounts[raw] ?? 0) + 1
            typedCounts[raw] = count
            if count >= 2 {
                triggerBoost()
                report.warnings.append(
                    "你已经第 \(count) 次输入「\(raw)」了，原地重复输入相同内容不会得到新结果。请换一个关键词、尝试其他入口，或直接回复未找到。"
                )
            }
        }

        // 3. 点偏红圈记录（仅当上一步是成功发出的 tap 但画面未变化）
        if actionName == "tap", toolSucceeded, !screenChanged, let tapPoint {
            lastMissedTap = tapPoint
            report.missedTap = tapPoint
        } else {
            lastMissedTap = nil
        }

        // 4. 画面停滞 / 兜圈检测（仅针对会改变屏幕的操作）
        guard Self.screenActionNames.contains(actionName) else {
            return report
        }

        if !screenChanged {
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
                    "已连续 \(unchangedCount) 次操作后画面毫无变化。不要继续在原地重试：请立刻改用搜索/返回上一页换入口；若确认界面已到底或无目标，直接向用户汇报已看到的结果。"
                )
            } else if unchangedCount >= Self.noEffectWarn1 {
                let extra = actionName == "scroll"
                    ? "可能已经滑动到底部或滑错了分栏区域（大屏分栏请传入目标列表侧的 x 坐标）。"
                    : "请检查是否点偏、元素不可点击，或被弹窗/遮罩挡住。"
                report.warnings.append(
                    "连续 \(unchangedCount) 次操作后画面没有变化。\(extra)请换个位置、改用搜索或其他入口尝试。"
                )
            }
            return report
        }

        // 画面有变化：清零连续无效果计数，检查是否到达新页面还是在兜圈/同页动作回弹
        unchangedCount = 0
        guard !afterOutline.isEmpty else { return report }

        let beforeID = currentStateID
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
            if uniqueStates.count < Self.maxStoredStates {
                afterID = uniqueStates.count
                uniqueStates.append(afterOutline)
            } else {
                // 环形复用最老槽位，避免内存增长
                afterID = uniqueStates.count - 1
                uniqueStates.removeFirst()
                uniqueStates.append(afterOutline)
                // 索引左移 1，丢弃已淘汰的 0 号状态
                stateVisits = Dictionary(uniqueKeysWithValues: stateVisits.compactMap { key, val in
                    key > 0 ? (key - 1, val) : nil
                })
                stateTrail = stateTrail.compactMap { $0 > 0 ? $0 - 1 : nil }
                stateActionDepartures = Dictionary(uniqueKeysWithValues: stateActionDepartures.compactMap { key, val in
                    let parts = key.split(separator: ":", maxSplits: 1)
                    guard parts.count == 2, let oldID = Int(parts[0]), oldID > 0 else { return nil }
                    return ("\(oldID - 1):\(parts[1])", val)
                })
                bouncedBackKeys = Set(bouncedBackKeys.compactMap { key in
                    let parts = key.split(separator: ":", maxSplits: 1)
                    guard parts.count == 2, let oldID = Int(parts[0]), oldID > 0 else { return nil }
                    return "\(oldID - 1):\(parts[1])"
                })
            }
            stateVisits[afterID] = 1
            stateTrail.append(afterID)
            if stateTrail.count > Self.maxTrailLength { stateTrail.removeFirst() }
        }
        currentStateID = afterID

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
                        "你在同一页面已经第 \(departCount) 次以相同方向/区域执行 \(actionName) 后跳离并退回原页！说明刚才这个起手位置或方向触发了错误跳转，切勿再按同样姿势重复，请立刻换区域、改方向或换其他操作方式。"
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
                        "检测到你正在相同的 \(cycle.period) 个页面之间来回兜圈（已循环 \(cycle.rounds) 轮）。请立刻跳出循环，改用搜索或其他入口，或直接汇报目前已查到的结果。"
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
                    "你已第 \(visits) 次回到同一个页面。如果当前路径找不到目标，请立刻换一条入口，或直接告诉用户已查到的信息。"
                )
            }
        }

        return report
    }

    /// 用户中途温和插话补充新指引时，重置当前卡壳/红圈/回弹计数，给模型重新破局的空间。
    mutating func resetStuckForSteer() {
        unchangedCount = 0
        consecutiveFailures = 0
        lastMissedTap = nil
        stateActionDepartures.removeAll()
        bouncedBackKeys.removeAll()
        shouldCloseout = false
        closeoutReason = nil
    }

    /// 本步请求模型前调用：若处于卡壳破局窗口，消耗 1 步并返回 true（将豆包思考深度抬升至 low）。
    mutating func consumeBoost() -> Bool {
        guard boostTurnsLeft > 0 else { return false }
        boostTurnsLeft -= 1
        return true
    }

    /// 中途进度自查提醒（50% 与 ~78% 步数各触发一次，避免长任务盲跑）。
    mutating func progressCheck(turn: Int) -> String? {
        guard maxSteps >= 12 else { return nil }
        let stepNumber = turn + 1
        let half = maxSteps / 2
        let late = (maxSteps * 3) / 4 + 1
        if !midwayHalfWarned, stepNumber == half {
            midwayHalfWarned = true
            return "【中途自查】已执行一半步数（第 \(stepNumber)/\(maxSteps) 步）。如果当前入口走不通，请立刻换用搜索或其他路径；若目标不存在请如实回复。"
        }
        if !midwayLateWarned, stepNumber == late {
            midwayLateWarned = true
            return "【步数提醒】剩余步数不多（第 \(stepNumber)/\(maxSteps) 步）。请尽快完成最后关键操作，或直接整理目前已看到的内容回复用户。"
        }
        return nil
    }

    /// 比较两个 48×96 画面轮廓是否属于“同一个页面”（允许局部时间/小红点/光标微抖动）。
    static func screensSimilar(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard !a.isEmpty, a.count == b.count else { return false }
        var diffCells = 0
        for (x, y) in zip(a, b) where abs(Int(x) - Int(y)) > 18 {
            diffCells += 1
            if diffCells >= 45 { return false }
        }
        return true
    }

    /// 检测坐标（0...1 归一化）是否落入系统灵动岛 / 录屏胶囊禁区（误点会切回小白助手导致死循环）。
    /// 返回中文拦截说明；未落入禁区返回 nil。
    static func systemOverlayBlockReason(x: Double, y: Double, folds: Bool, size: (Double, Double)) -> String? {
        let landscape = size.0 > size.1
        let hit: Bool
        if folds {
            if landscape {
                // 折叠屏展开横屏：灵动岛在右上顶角
                hit = x >= 0.84 && y <= 0.11
            } else {
                // 折叠屏展开竖屏：右侧系统栏上方黑色灵动岛 + 录屏红点胶囊
                hit = x >= 0.85 && y <= 0.22
            }
        } else {
            // 直板 / 外屏竖屏：顶部居中灵动岛胶囊
            hit = !landscape && x >= 0.30 && x <= 0.70 && y <= 0.065
        }
        guard hit else { return nil }
        let mx = Int((x * 1000).rounded())
        let my = Int((y * 1000).rounded())
        return "拦截：(\(mx), \(my)) 属于系统灵动岛/录屏胶囊区域（里面的向上箭头 ^ 不是回顶部按钮），点击会误切回小白助手。若要一键回到顶部，请改为点击目标列表正上方的 App 最顶边安全区（单栏 App 点左上偏中 x≈180, y≈18；分栏 App 点目标栏顶部 y≈18）；若无反应再调用 scroll(direction=\"up\", amount=\"page\")。"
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

    private func matchState(_ outline: [UInt8]) -> Int? {
        for (index, known) in uniqueStates.enumerated() where Self.screensSimilar(known, outline) {
            return index
        }
        return nil
    }
}
