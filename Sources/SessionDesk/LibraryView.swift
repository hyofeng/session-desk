import SessionCore
import SwiftUI

private struct Filter: Equatable {
    let query: String
    let fullText: Bool
    let source: Provider?
    let project: String?
    let section: SectionChoice
    let scan: Date
}

struct LibraryView: View {
    @State private var desk = Desk()
    @State private var showInfo = false
    @FocusState private var searchFocused: Bool
    @Environment(\.scenePhase) private var phase

    private var filter: Filter {
        Filter(query: desk.query, fullText: desk.searchBody, source: desk.source, project: desk.project,
               section: desk.section, scan: desk.snapshot.scannedAt)
    }

    var body: some View {
        NavigationSplitView {
            Sidebar(desk: desk)
        } content: {
            ConversationList(desk: desk)
                .navigationSplitViewColumnWidth(min: 286, ideal: 348, max: 490)
        } detail: {
            Group {
                if desk.selection.count > 1 {
                    MultipleSelection(desk: desk)
                } else if let current = desk.current {
                    Reader(desk: desk, session: current).id(current.id)
                } else if desk.refreshing || desk.searching {
                    ProgressView(desk.searching ? "正在搜索对话正文" : "正在读取本机对话")
                } else {
                    ContentUnavailableView("选择一条对话", systemImage: "bubble.left.and.text.bubble.right",
                                           description: Text("从列表中选择对话，按住 ⌘ 或 ⇧ 可多选。"))
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .navigationTitle("Session Desk")
        .searchable(text: $desk.query, placement: .toolbar,
                    prompt: Text(desk.searchBody ? "搜索对话正文" : "标题、提问、项目或 ID"))
        .searchFocused($searchFocused)
        .focusedSceneValue(\.sessionSearchFocus, $searchFocused)
        .toolbar { tools }
        .overlay(alignment: .bottom) {
            if let message = desk.feedback {
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium)).padding(.horizontal, 17).padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                    .padding(.bottom, 74)
                    .allowsHitTesting(false)
                    .task(id: message) {
                        do {
                            try await Task.sleep(for: .seconds(2))
                            desk.feedback = nil
                        } catch {}
                    }
            }
        }
        .sheet(item: $desk.review) { review in
            RemovalSheet(desk: desk, plan: review.plan).interactiveDismissDisabled(desk.deleting)
        }
        .alert(item: $desk.notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.body), dismissButton: .default(Text("知道了")))
        }
        .task { await desk.refresh() }
        .task(id: filter) { await desk.updateSearch() }
        .task(id: desk.current) { await desk.readCurrent() }
        .onChange(of: phase) { _, value in
            if value == .active, desk.review == nil, !desk.busy,
               Date().timeIntervalSince(desk.snapshot.scannedAt) > 30 {
                Task { await desk.refresh() }
            }
        }
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            let starred = desk.current.map(desk.isStarred) ?? false
            Button {
                if let session = desk.current { desk.toggleStar(session) }
            } label: {
                Label(starred ? "取消收藏" : "收藏", systemImage: starred ? "star.fill" : "star")
                    .foregroundStyle(starred ? Color.orange : Color.primary)
            }
            .help(starred ? "取消收藏" : "收藏对话")
            .disabled(desk.current == nil)
            Button { desk.export() } label: {
                Label("导出 Markdown", systemImage: "square.and.arrow.up")
            }
            .help("导出 Markdown ⌘S").keyboardShortcut("s")
            .disabled(desk.transcript?.messages.isEmpty != false)
            Button { showInfo.toggle() } label: {
                Label("对话信息", systemImage: "info.circle")
            }
            .popover(isPresented: $showInfo, arrowEdge: .bottom) {
                if let session = desk.current { SessionInfo(desk: desk, session: session) }
            }
            .help("对话信息与关联记录").keyboardShortcut("i")
            .disabled(desk.current == nil)
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                Task { await desk.previewRemoval(desk.selection) }
            } label: {
                if desk.preparing {
                    ProgressView().controlSize(.small)
                } else {
                    Label("预览删除范围", systemImage: "trash")
                }
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.extraLarge)
            .disabled(desk.selection.isEmpty || desk.busy || desk.readOnlySelection)
            .keyboardShortcut(.delete, modifiers: .command)
            .help(desk.readOnlySelection ? "包含只读对话，请回到原客户端删除" : "预览删除范围 ⌘⌫")
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .primaryAction) {
            Toggle("全文", isOn: Binding(
                get: { desk.searchBody },
                set: { desk.searchBody = $0; searchFocused = true }
            ))
            .toggleStyle(.button)
            .help("在当前范围内搜索用户提问和 AI 回答")
        }
    }
}

private struct ConversationList: View {
    @Bindable var desk: Desk

    var body: some View {
        let rows = desk.visible
        ScrollViewReader { proxy in
            List(rows, selection: $desk.selection) { session in
                SessionRow(session: session, snippet: desk.snippets[session.id], starred: desk.isStarred(session))
                    .tag(session.id)
                    .contextMenu { context(session) }
            }
            .listStyle(.inset)
            .overlay {
                if rows.isEmpty && !desk.refreshing {
                    if desk.searching { ProgressView("查找正文…") }
                    else if !desk.query.isEmpty {
                        ContentUnavailableView.search(text: desk.query)
                    } else {
                        ContentUnavailableView("没有对话", systemImage: "tray",
                                               description: Text("选择其他来源或项目，或按 ⌘R 刷新。"))
                    }
                }
            }
            .safeAreaBar(edge: .top, spacing: 0) { listHeader(rows) }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if desk.selection.count > 1 {
                    HStack {
                        Text("已选 \(desk.selection.count) 条").foregroundStyle(.secondary)
                        Spacer()
                        Button("取消多选") {
                            if let first = rows.first(where: { desk.selection.contains($0.id) }) {
                                desk.selection = [first.id]
                            }
                        }
                        .buttonStyle(.glass)
                    }.padding(12)
                }
            }
            .onChange(of: rows.map(\.id)) { _, _ in
                if !desk.searching, let first = rows.first { proxy.scrollTo(first.id, anchor: .top) }
            }
        }
    }

    private func listHeader(_ rows: [Session]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(desk.heading).font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                Text("\(rows.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Picker("排序", selection: $desk.sort) {
                        ForEach(Ordering.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    Divider()
                    Button("全选当前列表") { desk.selection = Set(rows.map(\.id)) }
                        .disabled(rows.isEmpty)
                } label: {
                    Label("排序与多选", systemImage: "arrow.up.arrow.down").labelStyle(.iconOnly)
                }
                .menuStyle(.button).buttonStyle(.glass).buttonBorderShape(.circle)
                .menuIndicator(.hidden).fixedSize().help("排序与多选")
            }
            if desk.searching {
                HStack {
                    ProgressView(value: Double(desk.scanned), total: Double(max(1, desk.searchTotal)))
                    Text("\(desk.scanned) / \(desk.searchTotal)").font(.caption.monospacedDigit())
                }.foregroundStyle(.secondary)
            }
            if desk.searchFailures > 0 {
                Text("有 \(desk.searchFailures) 条正文未能完整读取").font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    @ViewBuilder private func context(_ session: Session) -> some View {
        let ids: Set<SessionID> = desk.selection.contains(session.id) ? desk.selection : [session.id]
        if ids.count == 1 {
            Button(desk.isStarred(session) ? "取消收藏" : "收藏对话", systemImage: "star") {
                desk.toggleStar(session)
            }
            Button("复制会话 ID", systemImage: "doc.on.doc") { desk.copy(session.id.value, message: "已复制会话 ID") }
            if let command = session.resumeCommand {
                Button("复制恢复命令", systemImage: "terminal") { desk.copy(command, message: "已复制恢复命令") }
            }
            Button("在访达中显示", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([session.file])
            }
            Divider()
        }
        if desk.snapshot.sessions.contains(where: { ids.contains($0.id) && !$0.canDelete }) {
            Label("只读对话请在原客户端删除", systemImage: "lock")
        } else {
            Button("删除 \(ids.count) 条对话…", systemImage: "trash", role: .destructive) {
                Task { await desk.previewRemoval(ids) }
            }.disabled(desk.busy)
        }
    }
}

private struct SessionRow: View {
    let session: Session
    let snippet: String?
    let starred: Bool

    private var date: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(session.updated) { return session.updated.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(session.updated) { return "昨天" }
        return session.updated.formatted(.dateTime.month(.defaultDigits).day().locale(Locale(identifier: "zh_CN")))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ProviderMark(provider: session.client, size: 16)
                Text(session.client.name).lineLimit(1)
                if !session.edition.isEmpty { Text(session.edition).lineLimit(1) }
                if !session.canDelete { Image(systemName: "lock").help("请在原客户端删除") }
                Text("·")
                Text(session.projectName).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if starred { Image(systemName: "star.fill").foregroundStyle(.orange) }
                Text(date).monospacedDigit()
            }
            .font(.caption).foregroundStyle(.secondary)
            Text(session.displayTitle).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            if let snippet {
                Text(snippet).lineLimit(2).foregroundStyle(.secondary)
            } else if !session.preview.isEmpty && session.preview != session.displayTitle {
                Text(session.preview).lineLimit(1).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 5) {
                    Text(session.relation.rawValue)
                    if session.relatedCount > 0 { Text("· \(session.relatedCount) 条关联") }
                    if !session.model.isEmpty { Text("· " + session.model).lineLimit(1) }
                }.foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .help(session.displayTitle)
    }
}
