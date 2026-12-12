import SessionCore
import SwiftUI

struct ClientDirectory: View {
    let desk: Desk
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected: Provider?

    private var visible: [Provider] {
        Provider.allCases.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) ||
            $0.rawValue.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let clients = visible
        let current = selected.flatMap { clients.contains($0) ? $0 : nil } ?? clients.first
        let totals = Dictionary(grouping: desk.snapshot.sessions, by: \.client)
        VStack(spacing: 0) {
            HStack {
                Text("会话来源").font(.title2.bold())
                Text("\(totals.count) / \(Provider.allCases.count) 个来源有本地记录")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                TextField("查找应用", text: $query)
                    .textFieldStyle(.roundedBorder).frame(width: 178)
            }
            .padding(18)
            Divider()
            HStack(spacing: 0) {
                List(clients, id: \.self, selection: $selected) { provider in
                    HStack {
                        ProviderMark(provider: provider, size: 21)
                        Text(provider.name).lineLimit(1)
                        Spacer(minLength: 5)
                        Text("\(totals[provider]?.count ?? 0)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 5)
                    .tag(provider)
                    .contentShape(Rectangle())
                }
                .listStyle(.inset).frame(width: 230)
                Divider()
                if let current {
                    details(current, sessions: totals[current] ?? [])
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
            Divider()
            HStack {
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let current {
                    Button("查看对话") {
                        desk.query = ""
                        desk.choose(.inbox)
                        desk.selectSource(current)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large).padding(16)
        }
        .frame(width: 708, height: 520)
        .onAppear { selected = desk.source ?? desk.activeClients.first ?? .codex }
        .onChange(of: query) { _, _ in selected = visible.first }
    }

    private func details(_ provider: Provider, sessions: [Session]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    ProviderMark(provider: provider, size: 39)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(provider.name).font(.title2.bold())
                        Text(sessions.isEmpty ? "未发现可读取的会话" : "已识别 \(sessions.count) 条，含 \(sessions.count { $0.isNested || $0.relation == .guardian }) 条关联记录")
                            .foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Label(provider.canDelete ? "支持删除预览" : "只读 · 可搜索和导出",
                          systemImage: provider.canDelete ? "checkmark.shield" : "lock")
                        .font(.headline)
                    Text(provider.managementNote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                Text("本地位置").font(.headline)
                switch Result(catching: { try desk.locations.paths(for: provider) }) {
                case .success(let paths):
                    ForEach(paths, id: \.self) { url in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "folder").foregroundStyle(.secondary)
                            Text((url.path as NSString).abbreviatingWithTildeInPath)
                                .font(.callout.monospaced()).lineLimit(4).textSelection(.enabled)
                            Spacer(minLength: 0)
                            if FileManager.default.fileExists(atPath: url.path) {
                                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                                    Label("在访达中显示", systemImage: "arrow.up.forward.square").labelStyle(.iconOnly)
                                }.buttonStyle(.borderless).help("在访达中显示")
                            }
                        }
                    }
                case .failure(let error): Text(error.localizedDescription).foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
    }
}
