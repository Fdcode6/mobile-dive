import SwiftUI

/// 聊天气泡底部的单行费用与 Token 小票胶囊（金额置左加粗高亮、最高布局优先级永不截断；点击弹出完整小票）。
struct TurnReceiptPill: View {
    let receipt: TurnUsageReceipt
    let action: () -> Void

    private var trailingSummary: String {
        if receipt.stepBills.isEmpty {
            return "本机直达"
        }
        return "\(receipt.compactModelLabel) · \(VolcPricing.formatTokens(receipt.totalTokens))"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(VolcPricing.formatReceiptRMB(receipt.totalCostRMB))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(FlightPalette.sea)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(2)

                Text("·")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(FlightPalette.quiet)

                Text(trailingSummary)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(FlightPalette.detail)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(FlightPalette.quiet)
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(FlightPalette.card.opacity(0.92), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(FlightPalette.border.opacity(0.8), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看本轮 Token 与费用明细：\(receipt.cardBadgeText)")
    }
}

/// 单轮指令的详细计费小票弹窗（逐步展示调用的模型、输入/缓存/输出 Token、语音播报字数与精确金额）。
struct TurnReceiptSheet: View {
    let receipt: TurnUsageReceipt
    @Environment(\.dismiss) private var dismiss

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard

                    if !receipt.stepBills.isEmpty {
                        stepsCard
                    }

                    voiceCard

                    Text("计费说明：按火山方舟与豆包语音 2.0 官方公开单价实时计算（DeepSeek 自动按北京时间区分工作日忙时与闲时半价；流式语音识别在免费额度内计 ¥0）。若账号内含赠送资源包，火山后台出账时将自动抵扣免单。")
                        .font(.caption2)
                        .foregroundStyle(FlightPalette.quiet)
                        .lineSpacing(3)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
            .background(FlightPalette.sheet.ignoresSafeArea())
            .navigationTitle("本轮计费明细")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(FlightPalette.ink)
                    }
                    .accessibilityLabel("关闭")
                }
            }
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(receipt.autoRouted ? "智能自动调度 · 本轮花费" : "固定模型 · 本轮花费")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(FlightPalette.detail)
                    Text(VolcPricing.formatReceiptRMB(receipt.totalCostRMB))
                        .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(FlightPalette.ink)
                }
                Spacer()
                if receipt.totalSavedByCacheRMB >= 0.0001 {
                    Text("缓存已省 \(VolcPricing.formatReceiptRMB(receipt.totalSavedByCacheRMB))")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(FlightPalette.sea)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(FlightPalette.seaSoft, in: Capsule())
                }
            }

            Divider().overlay(FlightPalette.border)

            VStack(alignment: .leading, spacing: 6) {
                receiptMetaRow(label: "执行指令", value: receipt.command)
                receiptMetaRow(label: "模型路径", value: receipt.modelsPathLabel)
                receiptMetaRow(
                    label: "Token 汇总",
                    value: receipt.stepBills.isEmpty
                        ? "0（本机快捷直达）"
                        : "共 \(VolcPricing.formatTokens(receipt.totalTokens))（输入 \(VolcPricing.formatTokens(receipt.totalPromptTokens)) · 缓存命中 \(receipt.cacheHitPercent)% · 输出 \(VolcPricing.formatTokens(receipt.totalCompletionTokens))）"
                )
                receiptMetaRow(label: "完成时间", value: Self.timeFormatter.string(from: receipt.timestamp))
            }
        }
        .padding(16)
        .background(FlightPalette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(FlightPalette.border.opacity(0.65), lineWidth: 0.75)
        )
    }

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("逐步推理明细（共 \(receipt.stepBills.count) 次调用）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(FlightPalette.detail)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(receipt.stepBills.enumerated()), id: \.element.id) { idx, bill in
                    if idx > 0 {
                        Divider().overlay(FlightPalette.border).padding(.leading, 14)
                    }
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("第 \(bill.stepIndex) 步 · \(bill.modelShortName)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(FlightPalette.ink)
                                if let offPeak = bill.isOffPeak {
                                    Text(offPeak ? "闲时半价" : "忙时")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(offPeak ? FlightPalette.sea : FlightPalette.detail)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(offPeak ? FlightPalette.seaSoft : FlightPalette.surfaceSoft, in: Capsule())
                                }
                            }
                            Text(bill.actionSummary)
                                .font(.caption)
                                .foregroundStyle(FlightPalette.detail)
                                .lineLimit(2)
                            Text("输入 \(bill.promptTokens)（缓存 \(bill.cachedTokens)）· 输出 \(bill.completionTokens)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(FlightPalette.quiet)
                        }
                        Spacer(minLength: 8)
                        Text(VolcPricing.formatReceiptRMB(bill.costRMB))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(FlightPalette.ink)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }
            }
            .background(FlightPalette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(FlightPalette.border.opacity(0.65), lineWidth: 0.75)
            )
        }
    }

    private var voiceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("语音链路明细")
                .font(.caption.weight(.semibold))
                .foregroundStyle(FlightPalette.detail)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("豆包流式语音识别 2.0")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(FlightPalette.ink)
                        Text("免费赠送时长额度内抵扣")
                            .font(.caption2)
                            .foregroundStyle(FlightPalette.quiet)
                    }
                    Spacer()
                    Text("¥0.00")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(FlightPalette.sea)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                Divider().overlay(FlightPalette.border).padding(.leading, 14)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Vivi 2.0 语音播报")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(FlightPalette.ink)
                        Text(receipt.ttsCharacters > 0
                             ? "云端合成 \(receipt.ttsCharacters) 字符 × ¥0.0003/字"
                             : "命中本地内置短语音包或静音模式")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(FlightPalette.quiet)
                    }
                    Spacer()
                    Text(VolcPricing.formatReceiptRMB(receipt.ttsCostRMB))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(FlightPalette.ink)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
            .background(FlightPalette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(FlightPalette.border.opacity(0.65), lineWidth: 0.75)
            )
        }
    }

    private func receiptMetaRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.caption)
                .foregroundStyle(FlightPalette.quiet)
                .frame(width: 58, alignment: .leading)
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(FlightPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

/// 设置（个人中心）里的「用量与账单」完整二级看板页。
struct UsageBillingPage: View {
    var embedded: Bool = false
    let close: () -> Void
    @ObservedObject private var ledger = UsageLedgerStore.shared
    @State private var selectedReceipt: TurnUsageReceipt?
    @State private var confirmingReset = false

    private static let rowDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    var body: some View {
        let today = ledger.todaySummary()
        let yesterday = ledger.yesterdaySummary()
        let month = ledger.thisMonthSummary()
        let lifetime = ledger.lifetimeSummary
        let breakdown = ledger.sourceBreakdown()

        FlightPage(title: "用量与账单", id: "billing.done", embedded: embedded, close: close) {
            overviewGrid(today: today, yesterday: yesterday, month: month, lifetime: lifetime)

            FlightSection(
                title: "模型与语音费用构成",
                footer: "单位：人民币（元）。Doubao-Seed 2.2 Turbo 全天按 ¥3/¥15（缓存 ¥0.15）/百万计费；DeepSeek V4.1 Flash 自动区分工作日高峰与晚间/周末闲时半价；Vivi 2.0 播报按 ¥0.0003/字计算（本地预置短语音与流式 ASR 均为 ¥0）。",
                inset: 18
            ) {
                VStack(spacing: 0) {
                    ForEach(Array(breakdown.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 {
                            Divider().overlay(FlightPalette.border).padding(.leading, 18)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(FlightPalette.ink)
                                Spacer()
                                Text(VolcPricing.formatSummaryRMB(item.costRMB))
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(FlightPalette.ink)
                            }
                            HStack {
                                Text(item.callsOrCharsLabel)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(FlightPalette.detail)
                                Spacer()
                                if lifetime.costRMB > 0 {
                                    Text("\(Int((item.share * 100).rounded()))%")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(FlightPalette.quiet)
                                }
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(FlightPalette.surfaceSoft)
                                    Capsule()
                                        .fill(FlightPalette.action)
                                        .frame(width: max(item.costRMB > 0 ? 6 : 0, geo.size.width * item.share))
                                }
                            }
                            .frame(height: 5)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                    }
                }
            }

            FlightSection(
                title: "逐轮消费流水（最近 \(ledger.receipts.count) 轮）",
                footer: ledger.receipts.isEmpty ? "开始语音或文字操控后，每一轮使用的 Token 与精确花费都会自动记录在这里。" : "点击任意一笔记录即可查看该轮每一步的模型与 Token 计费小票。",
                inset: 18
            ) {
                if ledger.receipts.isEmpty {
                    Text("暂无消费记录")
                        .font(.subheadline)
                        .foregroundStyle(FlightPalette.detail)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 22)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(ledger.receipts.prefix(100).enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 {
                                Divider().overlay(FlightPalette.border).padding(.leading, 18)
                            }
                            Button {
                                selectedReceipt = item
                            } label: {
                                HStack(alignment: .center, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.command)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(FlightPalette.ink)
                                            .lineLimit(1)
                                        Text("\(Self.rowDateFormatter.string(from: item.timestamp)) · \(item.modelsPathLabel) · \(VolcPricing.formatTokens(item.totalTokens)) tokens")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(FlightPalette.detail)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    HStack(spacing: 4) {
                                        Text(VolcPricing.formatReceiptRMB(item.totalCostRMB))
                                            .font(.subheadline.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(FlightPalette.ink)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(FlightPalette.quiet)
                                    }
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RowButton())
                        }
                    }
                }
            }

            if lifetime.turns > 0 {
                FlightSection(footer: "仅清空本机统计的账单流水，不影响火山引擎云端账户与历史聊天记录。") {
                    Button(role: .destructive) {
                        confirmingReset = true
                    } label: {
                        FlightRow(title: "重置本机账单统计", note: "清空已累计的 \(lifetime.turns) 轮花费记录", icon: "trash", hue: .rose)
                    }
                    .buttonStyle(RowButton())
                }
            }
        }
        .sheet(item: $selectedReceipt) { receipt in
            TurnReceiptSheet(receipt: receipt)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .alert("确认重置本机账单统计？", isPresented: $confirmingReset) {
            Button("清空账单统计", role: .destructive) { ledger.clearAll() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清空后将从下一轮操作起重新累计本机 Token 与费用。")
        }
    }

    private func overviewGrid(
        today: UsageLedgerStore.PeriodSummary,
        yesterday: UsageLedgerStore.PeriodSummary,
        month: UsageLedgerStore.PeriodSummary,
        lifetime: UsageLedgerStore.PeriodSummary
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                summaryTile(
                    title: "今日花费",
                    amount: VolcPricing.formatSummaryRMB(today.costRMB),
                    detail: "\(today.turns) 轮 · \(VolcPricing.formatTokens(today.totalTokens)) tokens",
                    highlight: true
                )
                summaryTile(
                    title: "昨日花费",
                    amount: VolcPricing.formatSummaryRMB(yesterday.costRMB),
                    detail: "\(yesterday.turns) 轮 · \(VolcPricing.formatTokens(yesterday.totalTokens)) tokens",
                    highlight: false
                )
                summaryTile(
                    title: "本月花费",
                    amount: VolcPricing.formatSummaryRMB(month.costRMB),
                    detail: "\(month.turns) 轮 · \(VolcPricing.formatTokens(month.totalTokens)) tokens",
                    highlight: false
                )
                summaryTile(
                    title: "累计总花费",
                    amount: VolcPricing.formatSummaryRMB(lifetime.costRMB),
                    detail: lifetime.savedByCacheRMB >= 0.0005
                        ? "缓存累计省 \(VolcPricing.formatSummaryRMB(lifetime.savedByCacheRMB))"
                        : "共 \(lifetime.turns) 轮操控",
                    highlight: false,
                    greenDetail: lifetime.savedByCacheRMB >= 0.0005
                )
            }
        }
    }

    private func summaryTile(
        title: String,
        amount: String,
        detail: String,
        highlight: Bool,
        greenDetail: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(FlightPalette.detail)
            Text(amount)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(highlight ? FlightPalette.action : FlightPalette.ink)
            Text(detail)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(greenDetail ? FlightPalette.sea : FlightPalette.quiet)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(FlightPalette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(highlight ? FlightPalette.action.opacity(0.35) : FlightPalette.border.opacity(0.65), lineWidth: highlight ? 1.2 : 0.75)
        )
    }
}
