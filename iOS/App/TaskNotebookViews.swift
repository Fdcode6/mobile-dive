import SwiftUI
import UniformTypeIdentifiers
import UIKit

@MainActor final class NotebookDirectory: ObservableObject {
    static let shared = NotebookDirectory()
    @Published private(set) var entries = TaskNotebookStore.shared.entries
    @Published private(set) var pending = TaskNotebookStore.shared.hasPending
    var latest: TaskNotebookStore.Entry? { entries.first { $0.checkpoint.resumable } }
    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: TaskNotebookStore.changed, object: nil, queue: .main) { _ in
            Task { @MainActor in
                self.entries = TaskNotebookStore.shared.entries
                self.pending = TaskNotebookStore.shared.hasPending
            }
        }
        center.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in TaskNotebookStore.shared.unlock() }
        }
    }
}

struct NotebookBanner: View {
    let entry: TaskNotebookStore.Entry
    let resume: (UUID) -> Void
    let hide: () -> Void
    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("上次未完「\(entry.checkpoint.goal)」").lineLimit(1)
                Text("已记 \(entry.count) 条（\(entry.checkpoint.steps) 步）").foregroundStyle(.secondary)
            }
            Spacer()
            Button("继续任务") { resume(entry.checkpoint.id) }.buttonStyle(.bordered)
            Button(action: hide) { Image(systemName: "xmark").padding(8) }.accessibilityLabel("隐藏提示")
        }.font(.footnote).padding(.horizontal, 8)
    }
}

struct NotebookPill: View {
    let id: UUID
    let checkpoint: UUID?
    let resume: ((UUID) -> Void)?
    @ObservedObject private var directory = NotebookDirectory.shared
    @State private var open = false
    var body: some View {
        if let entry = directory.entries.first(where: { $0.id == id }) {
            if entry.count > 0 {
                Button("📋 数据记录 · \(entry.count) 条 ›") { open = true }
                    .font(.subheadline).buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .sheet(isPresented: $open) { NotebookLibrary(selected: id, resume: resume) }
            }
            if let checkpoint, checkpoint == entry.checkpoint.id, entry.checkpoint.resumable, let resume {
                Button("继续此任务") { resume(checkpoint) }.buttonStyle(.bordered)
            }
        }
    }
}

struct NotebookLibrary: View {
    var selected: UUID?
    var resume: ((UUID) -> Void)?
    @ObservedObject private var directory = NotebookDirectory.shared
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: UUID?
    var body: some View {
        NavigationStack {
            Group {
                if let selected {
                    detail(selected)
                } else {
                    List {
                        if directory.pending { Text("有更改尚未保存，解锁后将重试。").foregroundStyle(.orange) }
                        ForEach(directory.entries) { entry in
                            NavigationLink {
                                detail(entry.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(entry.checkpoint.goal).lineLimit(2)
                                    Text("\(entry.count) 条 · \(entry.checkpoint.steps) 步 · \(entry.checkpoint.resumable ? "可继续" : entry.checkpoint.status == .completed ? "已结束" : "采集中")")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }.swipeActions {
                                if entry.checkpoint.status != .collecting {
                                    Button("删除", role: .destructive) { deleting = entry.id }
                                }
                            }
                        }
                    }
                    .overlay { if directory.entries.isEmpty && !directory.pending { ContentUnavailableView("暂无记录", systemImage: "book.closed") } }
                    .navigationTitle("本地数据记录本")
                }
            }
            .toolbar { Button("完成") { dismiss() } }
            .alert("删除整本记录和续跑断点？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("删除", role: .destructive) { if let deleting { TaskNotebookStore.shared.delete(deleting) } }
                Button("取消", role: .cancel) {}
            }
        }
    }

    @ViewBuilder private func detail(_ id: UUID) -> some View {
        if directory.entries.contains(where: { $0.id == id }), let book = TaskNotebookStore.shared.book(id) {
            List {
                Section {
                    Text(book.checkpoint.goal).font(.headline)
                    Text(book.totals.text).monospacedDigit()
                    if directory.pending { Text("本地写入待重试，请解锁后检查。").foregroundStyle(.orange) }
                    if !book.checkpoint.progressNote.isEmpty { Text(book.checkpoint.progressNote).foregroundStyle(.secondary) }
                    if book.checkpoint.resumable, let resume {
                        Button("继续此任务") { dismiss(); resume(book.checkpoint.id) }
                    }
                }
                Section("导出") {
                    Button("复制全文") { UIPasteboard.general.string = book.plainText }
                    ShareLink(item: NotebookCSV(text: book.csv), preview: SharePreview("数据记录.csv")) { Text("导出 CSV") }
                    ShareLink(item: NotebookText(text: book.plainText), preview: SharePreview("数据记录.txt")) { Text("导出 TXT") }
                }
                Section("明细 · \(book.items.count) 条") {
                    ForEach(book.items) { item in
                        Text(item.line)
                            .foregroundStyle(item.needsReview ? Color.orange : Color.primary)
                            .swipeActions {
                                if book.checkpoint.status != .collecting {
                                    Button("删除", role: .destructive) { edit(book.id, item.id, delete: true) }
                                    if item.needsReview { Button("确认入账") { edit(book.id, item.id, delete: false) }.tint(.green) }
                                }
                            }
                    }
                }
            }.navigationTitle("数据记录").navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("记录不可用", systemImage: "lock")
        }
    }

    private func edit(_ id: UUID, _ row: UUID, delete: Bool) {
        let store = TaskNotebookStore.shared
        guard var book = store.book(id), book.checkpoint.status != .collecting,
              let i = book.items.firstIndex(where: { $0.id == row }) else { return }
        if delete { book.items.remove(at: i) } else { book.items[i].needsReview = false }
        store.save(book)
    }
}

private struct NotebookCSV: Transferable {
    let text: String
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { Data($0.text.utf8) }.suggestedFileName("数据记录.csv")
    }
}

private struct NotebookText: Transferable {
    let text: String
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { Data($0.text.utf8) }.suggestedFileName("数据记录.txt")
    }
}
