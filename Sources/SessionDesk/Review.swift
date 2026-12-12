import SessionCore
import SwiftUI

struct SessionInfo: View {
    let desk: Desk
    let session: Session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("对话信息").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                field("来源", [session.client.name, session.edition, session.relation.rawValue].filter { !$0.isEmpty }.joined(separator: " · "))
                if !session.canDelete { field("管理", "本机只读，请在原客户端删除") }
                if let time = session.created { field("创建", time.formatted(date: .abbreviated, time: .standard)) }
                field("更新", session.updated.formatted(date: .abbreviated, time: .standard))
                if session.isDatabase { field("存储", "共享 SQLite 数据库") }
                else { field("大小", ByteCountFormatter.string(fromByteCount: session.byteCount, countStyle: .file)) }
                field("项目", session.project.isEmpty ? "未标记项目" : session.project)
                field("ID", session.id.value)
                if !session.aliases.isEmpty { field("回退版本", session.aliases.joined(separator: "\n")) }
            }.font(.callout)
            if let command = session.resumeCommand {
                HStack {
                    Text(command).lineLimit(2).font(.caption.monospaced()).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    Button("复制恢复命令") { desk.copy(command, message: "已复制恢复命令"); dismiss() }
                }
            }
            HStack {
                Button("复制 ID") { desk.copy(session.id.value, message: "已复制会话 ID") }
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([session.file]) }
                if let parent = session.parent {
                    Button("查看上级") { dismiss(); desk.reveal(parent) }
                }
            }
            let children = desk.snapshot.sessions.filter { $0.parent == session.id }
            if !children.isEmpty {
                Divider()
                Text("直接关联 · \(children.count)").font(.subheadline.weight(.medium))
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(children) { child in
                            Button {
                                dismiss()
                                desk.reveal(child.id)
                            } label: {
                                HStack {
                                    Text(child.relation.rawValue).foregroundStyle(.secondary)
                                    Text(child.displayTitle).lineLimit(1)
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain)
                        }
                    }.padding(.vertical, 2)
                }.frame(height: min(CGFloat(children.count) * 28, 210))
            }
        }.padding(18).frame(width: 390)
    }

    private func field(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .top) {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).lineLimit(4).truncationMode(.middle).help(value)
        }
    }
}

struct MultipleSelection: View {
    let desk: Desk
    var body: some View {
        let selected = desk.snapshot.sessions.filter { desk.selection.contains($0.id) }
        VStack(spacing: 15) {
            Image(systemName: "square.stack.3d.up").font(.system(size: 38, weight: .light)).foregroundStyle(Color.accentColor)
            Text("已选择 \(selected.count) 条对话").font(.title2.weight(.semibold))
            Text(Provider.allCases.compactMap { provider -> String? in
                let count = selected.count { $0.client == provider }
                return count == 0 ? nil : "\(provider.name) \(count)"
            }.joined(separator: "  ·  ")).foregroundStyle(.secondary)
            if desk.readOnlySelection {
                Label("选择中有只读对话，请取消选中这些对话后再删除。", systemImage: "lock")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Button("预览删除范围…") { Task { await desk.previewRemoval(desk.selection) } }
                    .controlSize(.large).disabled(desk.busy)
                Text("确认前可以核对关联对话、文件和保留项。").font(.callout).foregroundStyle(.secondary)
            }
        }.multilineTextAlignment(.center).padding(20)
    }
}

struct RemovalSheet: View {
    let desk: Desk
    let plan: DeletionPlan
    @State private var showFiles = Set<SessionID>()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: plan.blockers.isEmpty ? "trash.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 34)).foregroundStyle(plan.blockers.isEmpty ? Color.red : Color.orange)
                VStack(alignment: .leading, spacing: 5) {
                    Text(plan.blockers.isEmpty ? "永久删除这些对话？" : "现在无法安全删除")
                        .font(.title2.bold())
                    Text("已选 \(plan.selection.count) 条，另含 \(plan.items.count - plan.selection.count) 条关联记录。独立文件 \(plan.fileCount) 个，数据库会话 \(plan.items.count { $0.database != nil }) 条。")
                        .foregroundStyle(.secondary)
                }
            }
            if plan.blockers.isEmpty {
                Text("会同时清理下方列出的本地文件、附属目录和匹配的客户端索引。此操作无法撤销。")
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !plan.blockers.isEmpty {
                        Text(plan.blockers.joined(separator: "\n\n"))
                            .foregroundStyle(.orange).textSelection(.enabled)
                    }
                    if plan.providers.contains(.codex) {
                        note("Codex", "调用原生命令删除相关线程，同步清理本机目录条目和关联审批日志。")
                    }
                    if plan.providers.contains(.claude) {
                        note("Claude Code", "包含同 ID 的文件副本、回退版本、BTW 旁支和匹配的 Desktop 元数据。")
                    }
                    if plan.providers.contains(.agy) {
                        note("Antigravity", "清理会话树、摘要、历史和最近使用记录。保留 IDE 中实际存在的同名会话。")
                    }
                    if plan.items.contains(where: { $0.database != nil }) {
                        note("共享数据库", "只删除所选 ID 对应的会话、消息和关联记录，保留数据库文件。")
                    }
                    if !plan.retainedFiles.isEmpty {
                        note("保留同 ID 的旧格式文件", "数据库记录删除后，以下文件会重新出现在列表中，可单独核对。")
                        Text(plan.retainedFiles.map { ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n"))
                            .textSelection(.enabled).font(.caption.monospaced())
                    }
                    if plan.providers.contains(.kimi) { note("Kimi Code", "删除会话目录，同时写入删除索引和更新标记。") }
                    if plan.providers.contains(.openclaw) { note("OpenClaw", "同步清理所属代理的 sessions.json 里匹配的索引项。") }
                    if plan.fileCount > 0 {
                        note("独立文件大小", ByteCountFormatter.string(fromByteCount: plan.totalBytes, countStyle: .file))
                    }
                    if !plan.preserved.isEmpty {
                        Text("保留 \(plan.preserved.count) 条独立分叉").fontWeight(.medium)
                        Text(plan.preserved.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Divider()
                    ForEach(plan.items.sorted {
                        let first = plan.selection.contains($0.id)
                        let second = plan.selection.contains($1.id)
                        return first == second ? $0.id < $1.id : first
                    }) { row in
                        removalRow(row)
                    }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                if desk.deleting {
                    ProgressView().controlSize(.small)
                    Text("正在核对并删除…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { desk.review = nil }.keyboardShortcut(.cancelAction).disabled(desk.deleting)
                if plan.blockers.isEmpty {
                    Button("永久删除", role: .destructive) {
                        Task { await desk.confirm(plan) }
                    }
                    .buttonStyle(.borderedProminent).tint(.red).disabled(desk.deleting)
                }
            }.controlSize(.large)
        }
        .padding(24).frame(width: 586, height: 515)
    }

    private func note(_ name: String, _ content: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).fontWeight(.semibold)
            Text(content).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func removalRow(_ row: Removal) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { showFiles.contains(row.id) },
            set: { value in
                if value { showFiles.insert(row.id) } else { showFiles.remove(row.id) }
            })
        ) {
            VStack(alignment: .leading, spacing: 7) {
                if !row.project.isEmpty { Text(row.project) }
                if let db = row.database { Text("按 ID 删除 · " + (db.path as NSString).abbreviatingWithTildeInPath) }
                else if row.files.isEmpty { Text("仅有索引记录") }
                ForEach(row.files, id: \.self) { url in
                    Text((url.path as NSString).abbreviatingWithTildeInPath).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 24).padding(.top, 5)
        } label: {
            HStack(spacing: 8) {
                ProviderMark(provider: row.id.provider)
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.title).lineLimit(1)
                    Text(row.id.value).lineLimit(1).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                Text(plan.selection.contains(row.id) ? "已选" : row.relation.rawValue)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
