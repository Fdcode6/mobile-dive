import SwiftUI

struct InstalledAppsPage: View {
    @ObservedObject private var catalog = InstalledAppCatalog.shared
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var showSync = false
    @State private var showClear = false

    var body: some View {
        let index = catalog.index
        let words = catalog.markedWords
        let query = InstalledAppIndex.key(search)
        let filtered = index.labels.filter { name in
            query.isEmpty || ([name] + (index.aliases[name] ?? []) + (index.userAliases[name] ?? []))
                .contains { InstalledAppIndex.key($0).contains(query) }
        }
        let featured = filtered.filter { name in
            name.contains { $0.isASCII && $0.isLetter } || index.aliases[name]?.isEmpty == false || index.userAliases[name] != nil
        }
        let other = filtered.filter { !featured.contains($0) }
        NavigationStack {
            List {
                Section {
                    LabeledContent("已收录应用", value: "\(index.labels.count) 个")
                    LabeledContent("最近同步", value: catalog.updatedAt?.formatted(date: .abbreviated, time: .shortened) ?? "尚未同步")
                    LabeledContent(catalog.activeASR == nil ? "下次连接热词" : "当前连接热词", value: "\(words.count) / 120")
                    if catalog.saveFailed { Text("保存失败，当前更改仅在内存中生效。").foregroundStyle(.red) }
                } footer: {
                    Text("标有「热词」的名称或别名会随语音连接发送给豆包，含唤醒词和偏好中的英文词，最多 120 个。修改在下次连接时生效。")
                }
                if filtered.isEmpty {
                    Text(query.isEmpty ? "检查连接或开始操控后会自动同步应用。" : "没有匹配的应用或别名。")
                        .foregroundStyle(.secondary)
                }
                rows("英文与关联别名", featured, words)
                rows("其他中文应用", other, words)
                Section {
                    Button("重新同步提示") { showSync = true }
                    Button("清空本地词库缓存", role: .destructive) { showClear = true }
                }
            }
            .navigationTitle("本机应用与英文词库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .searchable(text: $search, prompt: "搜索应用或别名")
            .alert("重新同步", isPresented: $showSync) { Button("知道了") {} } message: {
                Text("返回设置，点「检查连接」。下次开始操控时也会自动刷新。")
            }
            .confirmationDialog("清空应用列表和同步时间？自定义别名会保留。", isPresented: $showClear, titleVisibility: .visible) {
                Button("清空缓存", role: .destructive) { catalog.clearCache() }
            }
        }
    }

    @ViewBuilder private func rows(_ title: String, _ names: [String], _ words: Set<String>) -> some View {
        if !names.isEmpty {
            Section(title) {
                ForEach(names, id: \.self) { name in
                    let aliases = (catalog.index.userAliases[name] ?? []) + (catalog.index.aliases[name] ?? [])
                    NavigationLink {
                        AppAliasesPage(name: name)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            AppTerm(term: name, words: words)
                            if !aliases.isEmpty {
                                Text(aliases.map { words.contains($0.lowercased()) ? "\($0) · 热词" : $0 }.joined(separator: "、"))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct AppTerm: View {
    let term: String
    let words: Set<String>
    var body: some View {
        HStack {
            Text(term)
            if words.contains(term.lowercased()) { Text("热词").font(.caption).foregroundStyle(FlightPalette.action) }
        }
    }
}

private struct AppAliasesPage: View {
    let name: String
    @ObservedObject private var catalog = InstalledAppCatalog.shared
    @State private var input = ""

    var body: some View {
        let custom = catalog.index.userAliases[name] ?? []
        let automatic = catalog.index.aliases[name] ?? []
        let words = catalog.markedWords
        let clean = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let duplicate = ([name] + custom + automatic).contains { InstalledAppIndex.key($0) == InstalledAppIndex.key(clean) }
        List {
            Section("桌面名称与自动别名") {
                ForEach([name] + automatic, id: \.self) { AppTerm(term: $0, words: words) }
            }
            Section {
                ForEach(custom, id: \.self) { term in
                    HStack {
                        AppTerm(term: term, words: words)
                        Spacer()
                        Button("删除", role: .destructive) { catalog.setAliases(custom.filter { $0 != term }, for: name) }
                    }
                }
                HStack {
                    TextField("常说的名字", text: $input).autocorrectionDisabled()
                    Button("添加") { catalog.setAliases(custom + [clean], for: name); input = "" }
                        .disabled(duplicate || !LaunchName.valid(clean) || clean.count > 32 || !catalog.index.labels.contains(name))
                }
                if case .ambiguous = catalog.index.lookup(clean) {
                    Text("这个名字对应多个应用，需要先确认。").foregroundStyle(.secondary)
                } else if case .unique(let other) = catalog.index.lookup(clean), other != name {
                    Text("与「\(other)」重名，添加后将无法直接秒开。").foregroundStyle(.secondary)
                }
                if catalog.saveFailed { Text("保存失败，请稍后重试。").foregroundStyle(.red) }
            } header: { Text("自定义口语别名") } footer: {
                Text("最多 32 个字符。别名会优先加入云端语音热词，请勿填写隐私信息。")
            }
        }.navigationTitle(name)
    }
}
