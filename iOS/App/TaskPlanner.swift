import Foundation

/// 前置任务理解师产出的结构化「任务简报与交付验收单」。
struct TaskPlan: Equatable, Sendable {
    /// 完整 4 栏任务简报（目标应用 / 最终状态 / 推进思路 / 验收条件），注入任务首条消息。
    let brief: String
    /// 提炼后的单行核心验收条件摘要，用于贴在每帧截图标注和聊天步骤首行。
    let criteriaSummary: String
    /// 规划耗时（秒），仅用于调试统计。
    let elapsedSeconds: Double
}

/// 前置任务理解师：在多步任务开始时，用纯文本极速模型（Doubao-Seed 2.0 Mini Fast，不传截图）
/// 将口语指令转化为清晰的「任务简报 + 分情况推进思路 + 硬验收条件」，与语音确认/预开 App 并行执行。
enum TaskPlanner {
    static let plannerModelID = "doubao-seed-2-0-mini-260428"

    static let systemPrompt = """
    你是 iPhone 语音助手「小白助手」的任务规划师。
    你的职责：把机主口语化的需求，改写成一份给视觉执行 AI 看的极简「任务简报与交付验收单」，让执行 AI 无论当前停留在手机哪个界面，都知道怎么一步步推进、以及满足哪些硬条件才算真正完成。

    【写作铁律】
    1. 只输出纯文本的 4 个固定栏目，总字数控制在 100~180 字，严禁寒暄、解释或 Markdown 代码块。
    2. 严禁编造具体 App 里的菜单名、图标样式或坐标（因为你还没看到屏幕）；推进路径一律用“若处于什么状态→怎么处理”的通用条件句来写。
    3. 遇到“最新 / 最顶部 / 第一条 / 前 N 条 / 清空 / 查全部”等需求时，必须在验收条件里明确写清“已核实真正到达顶部/看够条数/已无残留”，防止执行 AI 看一眼当前屏就草草交差。
    4. 遇到“发消息 / 删除 / 付款 / 改设置”等写操作时，必须在验收条件里写清“已在画面上亲眼确认发送成功或状态已变更”（涉及付款或未明确授权的高风险删除则注明需先 confirm）。
    5. 结合常识补全明显意图（如查计时器/秒表→目标应用是「时钟」；查短信→「信息」），不要过度脑补用户没提的额外步骤。

    【固定输出格式】
    目标应用：<要进入的 App 名称；若在当前页面或桌面/通知栏完成则写明>
    最终状态：<完成后屏幕应该呈现的画面状态>
    推进思路：<用“若…则…”串联 2~4 条关键状态分支，含子页返回、列表回顶/搜索/翻找等>
    验收条件（全部满足才可 reply）：
    1. <可肉眼核实的条件一>
    2. <可肉眼核实的条件二>
    3. <可肉眼核实的条件三（按需 2~4 条）>
    """

    private static let trivialCommands: Set<String> = [
        "好", "好的", "行", "嗯", "哦", "谢谢", "感谢", "不用了", "算了",
        "停止", "停下", "暂停", "挂断", "结束", "拜拜", "再见", "退出",
        "继续", "下一步", "确定", "确认", "取消", "返回", "上滑", "下滑",
    ]

    /// 判断这条口语指令是否值得走前置规划师：跳过极短应答、单步快捷指令与停止词。
    static func shouldPlan(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        guard trimmed.count >= 4 else { return false }
        if trivialCommands.contains(trimmed) { return false }
        if PhoneMove.instant(raw) != nil { return false }
        return true
    }

    /// 优先走 2.0 Mini Fast 专属低延迟纯文本接入点；标准模式走常规模型 ID。
    static func endpoint(for setup: RouterSetup) -> (model: String, serviceTier: String?) {
        let fastEndpoint = RouterModel.doubaoFastEndpoints[plannerModelID]
        if setup.fast, let fastEndpoint {
            return (fastEndpoint, "fast")
        }
        return (plannerModelID, fastEndpoint != nil ? "default" : nil)
    }

    static func makeRequestBody(
        words: String,
        userMemory: String?,
        preopenedApp: String?,
        experiencesBlock: String? = nil,
        formFactor: DeviceFormFactor = .universal,
        setup: RouterSetup
    ) -> [String: Any] {
        let target = endpoint(for: setup)
        var userLines = [String]()
        if formFactor != .universal {
            userLines.append("当前屏幕形态：\(formFactor.label)")
        }
        if let memory = userMemory?.trimmingCharacters(in: .whitespacesAndNewlines), !memory.isEmpty {
            userLines.append(memory)
        }
        if let experiences = experiencesBlock?.trimmingCharacters(in: .whitespacesAndNewlines), !experiences.isEmpty {
            userLines.append(experiences)
        }
        if let preopenedApp, !preopenedApp.isEmpty {
            userLines.append("（系统提示：已预先尝试打开 \(preopenedApp)。）")
        }
        userLines.append("机主指令：\(words)")

        var body: [String: Any] = [
            "model": target.model,
            "stream": false,
            "temperature": 0,
            "max_tokens": 300,
            "reasoning_effort": "minimal",
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userLines.joined(separator: "\n")],
            ],
        ]
        if let tier = target.serviceTier {
            body["service_tier"] = tier
        }
        return body
    }

    /// 清洗模型输出并提取单行验收条件摘要；若输出过短或异常则返回 nil 触发静默降级。
    static func parseResponse(_ raw: String, elapsed: Double = 0) -> TaskPlan? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
            let stripped = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            cleaned = stripped.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard cleaned.count >= 16 else { return nil }
        if cleaned.count > 700 {
            cleaned = String(cleaned.prefix(700)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let summary = extractCriteriaSummary(from: cleaned)
        return TaskPlan(brief: cleaned, criteriaSummary: summary, elapsedSeconds: elapsed)
    }

    /// 从 4 栏简报里抽取紧凑单行验收清单（用于贴在每帧截图标注与步骤栏首行）。
    static func extractCriteriaSummary(from brief: String) -> String {
        let lines = brief
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var inCriteria = false
        var items = [String]()
        var finalState: String?

        for line in lines {
            if line.hasPrefix("最终状态：") || line.hasPrefix("最终状态:") {
                finalState = String(line.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if line.contains("验收条件") {
                inCriteria = true
                if let colon = line.firstIndex(where: { $0 == "：" || $0 == ":" }) {
                    let tail = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tail.isEmpty { items.append(stripListPrefix(tail)) }
                }
                continue
            }
            if inCriteria {
                let item = stripListPrefix(line)
                if !item.isEmpty { items.append(item) }
            }
        }

        let joined: String
        if !items.isEmpty {
            joined = items.prefix(4).joined(separator: "；")
        } else if let finalState, !finalState.isEmpty {
            joined = finalState
        } else {
            joined = lines.first ?? brief
        }
        let limit = 96
        if joined.count > limit {
            return String(joined.prefix(limit - 1)) + "…"
        }
        return joined
    }

    private static func stripListPrefix(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 去掉诸如 "1. "、"1、"、"- "、"• "、"① " 等常见列表编号
        if let range = s.range(of: #"^(?:[0-9]{1,2}[\.\、\)\s]+|[-•·①②③④⑤]+\s*)"#, options: .regularExpression) {
            s.removeSubrange(range)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 异步调用豆包极速纯文本接口生成任务简报；超时或网络异常自动返回 nil，绝不阻塞主流程。
    static func plan(
        words: String,
        userMemory: String?,
        preopenedApp: String?,
        experiencesBlock: String? = nil,
        formFactor: DeviceFormFactor = .universal,
        setup: RouterSetup,
        apiKey: String,
        session: URLSession,
        timeoutSeconds: Double = 2.5
    ) async -> TaskPlan? {
        guard setup.provider == .doubao, !apiKey.isEmpty, shouldPlan(words) else { return nil }
        let started = Date()
        var request = URLRequest(url: setup.provider.chatURL, timeoutInterval: timeoutSeconds)
        request.httpMethod = "POST"
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.networkServiceType = .responsiveData
        guard let body = try? JSONSerialization.data(
            withJSONObject: makeRequestBody(
                words: words,
                userMemory: userMemory,
                preopenedApp: preopenedApp,
                experiencesBlock: experiencesBlock,
                formFactor: formFactor,
                setup: setup
            )
        ) else { return nil }
        request.httpBody = body

        let finalRequest = request
        return await withTaskGroup(of: TaskPlan?.self) { group in
            group.addTask {
                do {
                    let (data, response) = try await session.data(for: finalRequest)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let choices = json["choices"] as? [[String: Any]],
                          let message = choices.first?["message"] as? [String: Any],
                          let content = message["content"] as? String else { return nil }
                    return parseResponse(content, elapsed: Date().timeIntervalSince(started))
                } catch {
                    return nil
                }
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
