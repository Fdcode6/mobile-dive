import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 「执行与排查日志」界面：按任务轮次完整展示任务简报、每步坐标/思考/画面变化、守卫提醒与最终交付。
struct ExecutionLogPage: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "全部"
        case issues = "异常/止损"
        var id: String { rawValue }
    }

    let close: () -> Void
    @ObservedObject private var store = ExecutionLogStore.shared
    @State private var filter: Filter = .all
    @State private var expandedIDs: Set<UUID> = []
    @State private var copiedID: UUID? = nil
    @State private var confirmClear = false

    private var filtered: [ExecutionLogRun] {
        switch filter {
        case .all:
            return store.runs
        case .issues:
            return store.runs.filter { run in
                run.status == .closeout || run.status == .failed || run.steps.contains { !$0.ok || !$0.warnings.isEmpty || $0.screenChanged == false }
            }
        }
    }

    var body: some View {
        FlightPage(title: "执行与排查日志", close: close) {
            HStack(spacing: 8) {
                ForEach(Filter.allCases) { f in
                    let selected = filter == f
                    Button { filter = f } label: {
                        Text(f.rawValue)
                            .font(.caption.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? FlightPalette.action : FlightPalette.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selected ? FlightPalette.actionSoft : FlightPalette.card, in: Capsule())
                            .overlay(Capsule().strokeBorder(selected ? FlightPalette.action.opacity(0.4) : FlightPalette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 4)
                if !store.runs.isEmpty {
                    ShareLink(item: store.exportAll()) {
                        Label("导出", systemImage: "square.and.arrow.up")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(FlightPalette.action)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(FlightPalette.actionSoft, in: Capsule())
                    }
                    Button { confirmClear = true } label: {
                        Image(systemName: "trash")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(FlightPalette.danger)
                            .padding(7)
                            .background(FlightPalette.dangerSoft, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .alert("确定清空全部 \(store.runs.count) 条执行日志？", isPresented: $confirmClear) {
                        Button("清空日志", role: .destructive) { store.clearAll() }
                        Button("取消", role: .cancel) {}
                    }
                }
            }
            .padding(.horizontal, 4)

            if filtered.isEmpty {
                FlightSection(title: "运行记录") {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(FlightPalette.quiet)
                        Text(store.runs.isEmpty ? "暂无执行日志" : "当前筛选下没有匹配记录")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(FlightPalette.ink)
                        Text("每次给小白下达多步语音或文字指令后，都会在这里完整记录：任务简报、每一步精确坐标与思考、画面是否变化以及守卫告警，方便回看排查。")
                            .font(.caption)
                            .foregroundStyle(FlightPalette.detail)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                    .padding(.horizontal, 16)
                }
            } else {
                ForEach(filtered) { run in
                    ExecutionLogRunCard(
                        run: run,
                        expanded: expandedIDs.contains(run.id) || filtered.first?.id == run.id && expandedIDs.isEmpty,
                        copied: copiedID == run.id,
                        formattedText: store.formatRun(run),
                        onToggle: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if expandedIDs.isEmpty, let first = filtered.first {
                                    expandedIDs.insert(first.id)
                                }
                                if expandedIDs.contains(run.id) {
                                    expandedIDs.remove(run.id)
                                } else {
                                    expandedIDs.insert(run.id)
                                }
                            }
                        },
                        onCopy: {
                            #if canImport(UIKit)
                            UIPasteboard.general.string = store.formatRun(run)
                            #endif
                            copiedID = run.id
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                if copiedID == run.id { copiedID = nil }
                            }
                        }
                    )
                }
            }
        }
    }
}

private struct ExecutionLogRunCard: View {
    let run: ExecutionLogRun
    let expanded: Bool
    let copied: Bool
    let formattedText: String
    let onToggle: () -> Void
    let onCopy: () -> Void

    private var statusColor: (fg: Color, bg: Color) {
        switch run.status {
        case .succeeded: return (FlightPalette.sea, FlightPalette.seaSoft)
        case .closeout, .failed: return (FlightPalette.danger, FlightPalette.dangerSoft)
        case .running: return (FlightPalette.action, FlightPalette.actionSoft)
        case .cancelled: return (FlightPalette.detail, FlightPalette.surfaceSoft)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(run.status.label)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(statusColor.fg)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(statusColor.bg, in: Capsule())

                        Text(run.formFactor.label)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(FlightPalette.detail)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(FlightPalette.surface, in: Capsule())

                        Text("\(run.steps.count) 步")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(FlightPalette.quiet)

                        if let dur = run.durationSeconds {
                            Text(String(format: "%.1fs", dur))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(FlightPalette.quiet)
                        }

                        Spacer(minLength: 4)

                        Text(run.startedAt, format: .dateTime.month().day().hour().minute().second())
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(FlightPalette.quiet)

                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(FlightPalette.quiet)
                    }

                    Text(run.command)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FlightPalette.ink)
                        .multilineTextAlignment(.leading)
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Divider().overlay(FlightPalette.border.opacity(0.6))
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Text("模型：\(run.modelName)\(run.screenSizeText.isEmpty ? "" : " · \(run.screenSizeText)")")
                            .font(.caption2)
                            .foregroundStyle(FlightPalette.detail)
                        Spacer()
                        Button(action: onCopy) {
                            Label(copied ? "已复制" : "复制本轮", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(copied ? FlightPalette.sea : FlightPalette.action)
                        }
                        .buttonStyle(.plain)
                        ShareLink(item: formattedText) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(FlightPalette.action)
                        }
                    }

                    if !run.steers.isEmpty {
                        logBlock(title: "中途补充指令", tint: FlightPalette.action, bg: FlightPalette.actionSoft) {
                            Text(run.steers.joined(separator: "；"))
                                .font(.caption)
                                .foregroundStyle(FlightPalette.ink)
                        }
                    }

                    if let brief = run.planBrief, !brief.isEmpty {
                        let timeTag = run.planElapsed.map { String(format: "（%.2fs）", $0) } ?? ""
                        logBlock(title: "前置任务简报\(timeTag)", tint: FlightPalette.actionDeep, bg: FlightPalette.lilacSoft) {
                            Text(brief)
                                .font(.caption)
                                .foregroundStyle(FlightPalette.ink)
                                .textSelection(.enabled)
                        }
                    }

                    if !run.steps.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("执行轨迹（\(run.steps.count) 步）")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(FlightPalette.detail)
                            ForEach(run.steps) { step in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                                        Text("\(step.index).")
                                            .font(.caption2.weight(.bold).monospacedDigit())
                                            .foregroundStyle(FlightPalette.quiet)
                                        Text(step.ok ? "✓" : "✗")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(step.ok ? FlightPalette.sea : FlightPalette.danger)
                                        Text(step.detail)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(FlightPalette.ink)
                                        if step.boosted {
                                            Text("升档")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(FlightPalette.actionDeep)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(FlightPalette.lilacSoft, in: Capsule())
                                        }
                                        if let changed = step.screenChanged {
                                            Text(changed ? "画面变化" : "无变化")
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(changed ? FlightPalette.sea : FlightPalette.warn)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(changed ? FlightPalette.seaSoft : FlightPalette.warnSoft, in: Capsule())
                                        }
                                    }

                                    if let thought = step.thought, !thought.isEmpty {
                                        Text("思考：\(thought)")
                                            .font(.caption2)
                                            .foregroundStyle(FlightPalette.detail)
                                            .padding(.leading, 16)
                                    }
                                    if let note = step.toolNote, !note.isEmpty {
                                        Text("反馈：\(note)")
                                            .font(.caption2)
                                            .foregroundStyle(step.ok ? FlightPalette.quiet : FlightPalette.danger)
                                            .padding(.leading, 16)
                                    }
                                    ForEach(Array(step.warnings.enumerated()), id: \.offset) { _, w in
                                        Text("⚠️ 守卫：\(w)")
                                            .font(.caption2)
                                            .foregroundStyle(FlightPalette.warn)
                                            .padding(.leading, 16)
                                    }
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(FlightPalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }

                    if let reason = run.closeoutReason, !reason.isEmpty {
                        logBlock(title: "守卫止损原因", tint: FlightPalette.danger, bg: FlightPalette.dangerSoft) {
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(FlightPalette.ink)
                        }
                    }

                    if !run.finalReply.isEmpty {
                        logBlock(title: "最终回复", tint: FlightPalette.ink, bg: FlightPalette.surface) {
                            Text(run.finalReply)
                                .font(.caption)
                                .foregroundStyle(FlightPalette.ink)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(14)
            }
        }
        .background(FlightPalette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(FlightPalette.border.opacity(0.8), lineWidth: 1))
    }

    private func logBlock<Content: View>(title: String, tint: Color, bg: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
