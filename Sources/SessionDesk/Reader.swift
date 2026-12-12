import SessionCore
import SwiftUI

struct Reader: View {
    @Bindable var desk: Desk
    let session: Session
    @State private var hit = 0

    private var messages: [Message] {
        (desk.transcript?.messages ?? []).filter { $0.role != .progress || desk.showProgress }
    }

    var body: some View {
        let rows = messages
        let query = desk.searchBody ? desk.normalizedQuery : ""
        let hits = query.isEmpty ? [] : rows.filter {
            $0.text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }.map(\.id)
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                header(rows.count)
                if let error = desk.readError {
                    ContentUnavailableView("无法读取正文", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else if let transcript = desk.transcript {
                    if !transcript.warnings.isEmpty {
                        Label(transcript.warnings.joined(separator: "\n"), systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 25).padding(.vertical, 9)
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 30) {
                            ForEach(rows) { row in
                                    MessageView(message: row, provider: session.client, query: query) {
                                    desk.copy(row.text, message: "已复制消息")
                                }
                                .id(row.id)
                            }
                        }
                        .frame(maxWidth: 860)
                        .padding(.horizontal, 30).padding(.vertical, 22)
                        .frame(maxWidth: .infinity)
                    }
                    .overlay {
                        if rows.isEmpty {
                            ContentUnavailableView("暂无可见正文", systemImage: "text.bubble",
                                                   description: Text("本地记录中没有可显示的提问或回答。"))
                        }
                    }
                    .safeAreaBar(edge: .bottom, spacing: 0) {
                        readerTools(proxy, rows: rows, hits: hits,
                                    hasProgress: transcript.messages.contains { $0.role == .progress })
                    }
                    .scrollEdgeEffectStyle(.soft, for: .bottom)
                    .onChange(of: hits, initial: true) { _, matches in
                        hit = 0
                        if let id = matches.first { proxy.scrollTo(id, anchor: .top) }
                    }
                } else {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
        }
    }

    private func readerTools(
        _ proxy: ScrollViewProxy, rows: [Message], hits: [Int], hasProgress: Bool
    ) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 14) {
                if !hits.isEmpty {
                    HStack(spacing: 2) {
                        Text("匹配消息 \(min(hit + 1, hits.count)) / \(hits.count)")
                            .monospacedDigit().padding(.leading, 10).padding(.trailing, 6)
                        jumpButton("上一条匹配", icon: "chevron.up") {
                            hit = (hit + hits.count - 1) % hits.count
                            proxy.scrollTo(hits[hit], anchor: .top)
                        }
                        jumpButton("下一条匹配", icon: "chevron.down") {
                            hit = (hit + 1) % hits.count
                            proxy.scrollTo(hits[hit], anchor: .top)
                        }
                    }
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .glassEffect(.regular, in: .capsule)
                } else if hasProgress {
                    Toggle(isOn: $desk.showProgress) {
                        Label("显示进度消息", systemImage: "list.bullet.indent")
                    }
                    .toggleStyle(.button).buttonStyle(.glass).controlSize(.extraLarge)
                    .help(desk.showProgress ? "隐藏进度消息" : "显示进度消息")
                } else {
                    Text(session.updated.formatted(date: .abbreviated, time: .shortened) + " 更新")
                        .lineLimit(1).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let first = rows.first, let last = rows.last {
                    HStack(spacing: 2) {
                        jumpButton("回到开头", icon: "arrow.up.to.line") {
                            proxy.scrollTo(first.id, anchor: .top)
                        }
                        jumpButton("跳到最后", icon: "arrow.down.to.line") {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .glassEffect(.regular, in: .capsule)
                }
            }
            .font(.callout)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    private func jumpButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly).font(.body.weight(.medium))
                .frame(width: 30, height: 30).contentShape(Circle())
        }
        .buttonStyle(.borderless).foregroundStyle(.primary).help(title)
    }

    private func header(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                ProviderMark(provider: session.client, size: 18)
                Text(session.client.name).fontWeight(.medium).fixedSize()
                if !session.edition.isEmpty { Text(session.edition).lineLimit(1) }
                if !session.canDelete {
                    Label("只读", systemImage: "lock").fixedSize().help("删除请使用原客户端")
                }
                if !session.model.isEmpty {
                    Text("·")
                    Text(session.model).lineLimit(1)
                }
                Spacer(minLength: 4)
                if session.archived { Image(systemName: "archivebox").help("已归档") }
                if session.relation != .main { Text(session.relation.rawValue).fixedSize() }
                Text("\(count) 条消息").monospacedDigit().fixedSize()
            }
            .font(.callout).foregroundStyle(.secondary)
            Text(session.displayTitle)
                .font(.system(size: 21, weight: .semibold)).lineLimit(2)
                .textSelection(.enabled).help(session.displayTitle)
            HStack(spacing: 6) {
                Image(systemName: "folder")
                Text(session.project.isEmpty ? "未标记项目" : (session.project as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer(minLength: 4)
                Button { desk.copy(session.id.value, message: "已复制会话 ID") } label: {
                    HStack(spacing: 4) {
                        Text(session.id.value.prefix(8)).monospaced()
                        Image(systemName: "doc.on.doc")
                    }
                }
                .buttonStyle(.plain).help("复制完整会话 ID")
            }.font(.callout).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 26).padding(.top, 12).padding(.bottom, 19)
    }
}

private struct MessageView: View {
    let message: Message
    let provider: Provider
    let query: String
    let copy: () -> Void
    @State private var hovered = false
    private var user: Bool { message.role == .user }

    var body: some View {
        VStack(alignment: user ? .trailing : .leading, spacing: 9) {
            HStack(spacing: 7) {
                if user {
                    Spacer()
                    copyButton
                    time
                    Text("我").fontWeight(.medium)
                    Image(systemName: "person.crop.circle.fill").font(.system(size: 20))
                        .foregroundStyle(Color.accentColor)
                } else {
                    ProviderMark(provider: provider, size: 21)
                    Text(provider.name).fontWeight(.semibold)
                    if message.role == .progress { Text("进度").foregroundStyle(.secondary) }
                    time
                    copyButton
                    Spacer()
                }
            }.font(.callout)
            if user {
                richText(markdown: false)
                    .padding(.horizontal, 16).padding(.vertical, 13)
                    .background(Color.accentColor.opacity(0.095), in: RoundedRectangle(cornerRadius: 15))
                    .padding(.leading, 38)
            } else {
                richText(markdown: true)
                    .foregroundStyle(message.role == .progress ? .secondary : .primary)
                    .padding(.leading, 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
        .onHover { hovered = $0 }
    }

    private var copyButton: some View {
        Button(action: copy) {
            Image(systemName: "doc.on.doc").font(.caption)
                .foregroundStyle(.secondary).frame(width: 18, height: 18)
        }
        .buttonStyle(.plain).help("复制消息").accessibilityLabel("复制消息")
        .opacity(hovered ? 1 : 0.42)
    }

    @ViewBuilder private var time: some View {
        if let date = message.time {
            Text(date.formatted(date: .omitted, time: .shortened))
                .foregroundStyle(.secondary).help(date.formatted(date: .long, time: .standard))
        }
    }

    private func richText(markdown: Bool) -> some View {
        let text = MessageText.render(message.text, markdown: markdown, query: query)
        return Text(text)
            .font(.system(size: 15))
            .lineSpacing(5)
            .multilineTextAlignment(.leading)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

enum MessageText {
    static func render(_ text: String, markdown: Bool, query: String) -> AttributedString {
        var body = AttributedString(text)
        if markdown, let value = try? AttributedString(markdown: text, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )) {
            body = value
            // 对话里的链接只作文字显示，避免打开来自历史记录的本地路径或外部资源。
            body.link = nil
            for run in value.runs where run.inlinePresentationIntent?.contains(.code) == true {
                body[run.range].font = .system(size: 13, design: .monospaced)
                body[run.range].backgroundColor = Color.secondary.opacity(0.09)
            }
        }
        if !query.isEmpty {
            var index = body.startIndex
            while index < body.endIndex,
                  let range = body[index...].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]),
                  !range.isEmpty {
                body[range].backgroundColor = Color.yellow.opacity(0.4)
                index = range.upperBound
            }
        }
        return body
    }
}
