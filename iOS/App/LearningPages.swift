import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 「小白经验本」界面：查看、筛选、置顶、手动亲授、删除与导出小白自动沉淀的手机操作经验。
struct ExperienceBookPage: View {
    let close: () -> Void
    @ObservedObject private var store = ExperienceStore.shared
    @AppStorage(ExperienceStore.autoLearnKey) private var autoLearn = true
    @State private var filter: DeviceFormFactor? = nil
    @State private var showAdd = false
    @State private var newScope = ""
    @State private var newTrigger = ""
    @State private var newLesson = ""
    @State private var newForm: DeviceFormFactor = .universal
    @State private var confirmClear = false

    private var filtered: [ExperienceItem] {
        guard let filter else { return store.items }
        return store.items.filter { $0.formFactor == filter }
    }

    var body: some View {
        FlightPage(title: "小白经验本", close: close) {
            FlightSection(
                title: "自动学习设置",
                footer: "开启后，每当任务遇到试错脱困、守卫纠偏或你中途口头提醒时，小白会在任务结束后的后台自动复盘沉淀经验（0 前台延迟）；若某条经验连续命中仍失败会自动淘汰。"
            ) {
                Switch(
                    title: "自动学习与沉淀",
                    note: autoLearn ? "已开启 · 越用越熟悉你的手机和 App" : "已暂停 · 仍会使用已有经验",
                    icon: "brain.head.profile",
                    hue: .lilac,
                    on: $autoLearn
                )
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showAdd.toggle() }
                } label: {
                    FlightRow(
                        title: "亲授一条经验",
                        note: "手动写下习惯或避坑方法（最高优先级，不会被 AI 覆盖）",
                        icon: showAdd ? "minus.circle.fill" : "plus.circle.fill",
                        hue: .sky
                    )
                }
                .buttonStyle(RowButton())
            }

            if showAdd {
                FlightSection(title: "新增机主亲授经验") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            TextField("场景/App（如 通知中心、QQ邮箱）", text: $newScope)
                                .font(.subheadline)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(FlightPalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        TextField("触发场景（如 清理单条通知）", text: $newTrigger)
                            .font(.subheadline)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(FlightPalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        TextField("具体经验要点（如 卡片文字偏中右短距离左滑，避开外侧空白）", text: $newLesson, axis: .vertical)
                            .font(.subheadline)
                            .lineLimit(2...4)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(FlightPalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        HStack(spacing: 8) {
                            Text("适用形态")
                                .font(.caption)
                                .foregroundStyle(FlightPalette.detail)
                            ForEach(DeviceFormFactor.allCases) { form in
                                let picked = newForm == form
                                Button {
                                    newForm = form
                                } label: {
                                    Text(form.label)
                                        .font(.caption.weight(picked ? .semibold : .regular))
                                        .foregroundStyle(picked ? FlightPalette.action : FlightPalette.ink)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(picked ? FlightPalette.actionSoft : FlightPalette.surface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            Spacer(minLength: 0)
                        }

                        HStack {
                            Spacer()
                            Button("取消") {
                                withAnimation { showAdd = false }
                            }
                            .font(.subheadline)
                            .foregroundStyle(FlightPalette.detail)
                            .padding(.trailing, 8)

                            Button("保存经验") {
                                let lessonTrim = newLesson.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !lessonTrim.isEmpty else { return }
                                store.upsert(
                                    scope: newScope.isEmpty ? "通用" : newScope,
                                    formFactor: newForm,
                                    trigger: newTrigger.isEmpty ? "操作要点" : newTrigger,
                                    lesson: lessonTrim,
                                    source: .userTaught,
                                    pinned: true
                                )
                                newScope = ""
                                newTrigger = ""
                                newLesson = ""
                                newForm = .universal
                                withAnimation { showAdd = false }
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(FlightPalette.action, in: Capsule())
                            .disabled(newLesson.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(14)
                }
            }

            // 形态筛选条
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filterChip(title: "全部 (\(store.items.count))", target: nil)
                    ForEach(DeviceFormFactor.allCases) { form in
                        let cnt = store.items.filter { $0.formFactor == form }.count
                        filterChip(title: "\(form.label) (\(cnt))", target: form)
                    }
                }
                .padding(.horizontal, 4)
            }

            if filtered.isEmpty {
                FlightSection(title: "已沉淀经验") {
                    VStack(spacing: 8) {
                        Image(systemName: "sparkles.rectangle.stack")
                            .font(.title2)
                            .foregroundStyle(FlightPalette.quiet)
                        Text(store.items.isEmpty ? "还没有沉淀经验" : "当前筛选下暂无经验")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(FlightPalette.ink)
                        Text("正常使用小白操控手机，只要遇到一次试错脱困、纠偏或你口头教它，就会自动在这里沉淀出可复用的经验卡片。")
                            .font(.caption)
                            .foregroundStyle(FlightPalette.detail)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                    .padding(.horizontal, 16)
                }
            } else {
                FlightSection(title: "已沉淀经验（\(filtered.count) 条）") {
                    ForEach(filtered) { item in
                        ExperienceCardRow(
                            item: item,
                            onPin: { store.togglePin(item.id) },
                            onDelete: { store.delete(item.id) }
                        )
                    }
                }
            }

            if !store.items.isEmpty {
                FlightSection(title: "管理经验本") {
                    ShareLink(item: store.exportText()) {
                        FlightRow(title: "导出经验本", note: "以纯文本分享或备份全部 \(store.items.count) 条经验", icon: "square.and.arrow.up", hue: .sky) { RowArrow() }
                    }
                    .buttonStyle(RowButton())

                    Button { confirmClear = true } label: {
                        FlightRow(title: "清空全部经验", note: "重置为初始空白状态", icon: "trash", hue: .rose)
                    }
                    .buttonStyle(RowButton())
                    .alert("确定清空全部 \(store.items.count) 条经验？", isPresented: $confirmClear) {
                        Button("清空", role: .destructive) { store.clearAll() }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("清空后小白将重新从零开始学习沉淀，不影响配对和个人偏好记忆。")
                    }
                }
            }
        }
    }

    private func filterChip(title: String, target: DeviceFormFactor?) -> some View {
        let selected = filter == target
        return Button {
            filter = target
        } label: {
            Text(title)
                .font(.caption.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? FlightPalette.action : FlightPalette.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selected ? FlightPalette.actionSoft : FlightPalette.card, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? FlightPalette.action.opacity(0.4) : FlightPalette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

private struct ExperienceCardRow: View {
    let item: ExperienceItem
    let onPin: () -> Void
    let onDelete: () -> Void

    private var sourceColor: (fg: Color, bg: Color) {
        switch item.source {
        case .userTaught: return (FlightPalette.action, FlightPalette.actionSoft)
        case .recovered: return (FlightPalette.sea, FlightPalette.seaSoft)
        case .pitfall: return (FlightPalette.warn, FlightPalette.warnSoft)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(item.scope)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(FlightPalette.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(FlightPalette.surfaceSoft, in: Capsule())

                Text(item.formFactor.label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(FlightPalette.detail)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(FlightPalette.surface, in: Capsule())

                Text(item.source.label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(sourceColor.fg)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(sourceColor.bg, in: Capsule())

                Spacer(minLength: 4)

                Button(action: onPin) {
                    Image(systemName: item.pinned ? "pin.fill" : "pin")
                        .font(.caption)
                        .foregroundStyle(item.pinned ? FlightPalette.action : FlightPalette.quiet)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(FlightPalette.quiet)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }

            Text(item.trigger)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(FlightPalette.ink)

            Text(item.lesson)
                .font(.footnote)
                .foregroundStyle(FlightPalette.detail)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Text("命中成功 \(item.hits) 次 · 失误 \(item.misses) 次")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(FlightPalette.quiet)
                Spacer()
                Text(item.updatedAt, format: .dateTime.month().day().hour().minute())
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(FlightPalette.quiet)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

/// 「执行与排查日志」界面：按任务轮次完整展示命中经验、任务简报、每步坐标/思考/画面变化/守卫提醒与复盘结果。
struct ExecutionLogPage: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "全部"
        case issues = "异常/止损"
        case reflected = "含复盘"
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
        case .reflected:
            return store.runs.filter { run in
                if let note = run.reflectionNote { return note.contains("沉淀") || note.contains("更新") }
                return false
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
                        Text("每次给小白下达多步语音或文字指令后，都会在这里完整记录：命中的历史经验、任务简报、每一步精确坐标与思考、画面是否变化、守卫告警以及后台自学习复盘结果。")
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

                    if !expanded, let reflection = run.reflectionNote, reflection.contains("沉淀") || reflection.contains("更新") {
                        Text("🧠 \(reflection)")
                            .font(.caption)
                            .foregroundStyle(FlightPalette.action)
                            .lineLimit(1)
                    }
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

                    if !run.retrievedExperiences.isEmpty {
                        logBlock(title: "命中历史经验（\(run.retrievedExperiences.count) 条）", tint: FlightPalette.sea, bg: FlightPalette.seaSoft) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(run.retrievedExperiences.enumerated()), id: \.offset) { _, line in
                                    Text("• \(line)")
                                        .font(.caption)
                                        .foregroundStyle(FlightPalette.ink)
                                }
                            }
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

                    if let reflection = run.reflectionNote, !reflection.isEmpty {
                        logBlock(title: "后台自学习复盘", tint: FlightPalette.action, bg: FlightPalette.actionSoft) {
                            Text(reflection)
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
