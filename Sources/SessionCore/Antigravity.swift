import Foundation

struct AgyCatalog {
    private struct Entry {
        var workspace = ""
        var preview = ""
        var title = ""
        var first: Date?
        var last: Date?
    }

    var sessions = [Session]()
    var parents = [String: String]()
    var warnings = [String]()

    init(root: URL) throws {
        var index = [String: Entry]()
        let history = root.appending(path: "history.jsonl")
        if try FileStamp.read(history) != nil {
            _ = try FileStamp.file(history)
            try readLines(history) { line, _ in
                guard let row = try? jsonObject(line),
                      let id = row["conversationId"] as? String, id.isSessionID else { return true }
                var entry = index[id] ?? Entry()
                if let cwd = row["workspace"] as? String, !cwd.isEmpty { entry.workspace = cwd }
                if entry.preview.isEmpty, let message = row["display"] as? String {
                    entry.preview = message.abbreviated()
                }
                if let time = parseDate(row["timestamp"]) {
                    entry.first = entry.first ?? time
                    entry.last = time
                }
                index[id] = entry
                return true
            }
        }
        let dbURL = root.appending(path: "conversation_summaries.db")
        if try FileStamp.read(dbURL) != nil {
            let db = try Database(dbURL)
            let sql = """
                SELECT conversation_id, title, preview, parent_conversation_id, workspace_uris, last_modified_time
                FROM conversation_summaries
                """
            for row in try db.rows(sql) {
                guard let id = row["conversation_id"], id.isSessionID else { continue }
                if let parent = row["parent_conversation_id"], !parent.isEmpty {
                    guard parent.isSessionID else { throw LibraryError("Antigravity 父对话 ID 格式异常") }
                    parents[id] = parent
                }
                var entry = index[id] ?? Entry()
                if entry.workspace.isEmpty, let raw = row["workspace_uris"], !raw.trimmed.isEmpty {
                    let workspaces = try JSONDecoder().decode([String].self, from: Data(raw.utf8))
                    for value in workspaces {
                        if let url = URL(string: value), url.isFileURL, (url.host ?? "").isEmpty {
                            entry.workspace = url.path
                            break
                        }
                    }
                }
                if let title = row["title"], !title.trimmed.isEmpty { entry.title = title.abbreviated() }
                else { entry.title = row["preview"]?.abbreviated() ?? "" }
                if let updated = row["last_modified_time"] {
                    let date = parseDate(updated.replacingOccurrences(of: " ", with: "T"))
                    if let date, date > (entry.last ?? .distantPast) { entry.last = date }
                }
                index[id] = entry
            }
        }
        for file in try files(in: root.appending(path: "conversations"), depth: 1, matching: { $0.pathExtension == "db" }) {
            let id = file.deletingPathExtension().lastPathComponent
            guard id.isSessionID else { continue }
            var entry = index[id] ?? Entry()
            var cursor = id
            var seen: Set<String> = [id]
            while entry.workspace.isEmpty, let parent = parents[cursor], seen.insert(parent).inserted {
                entry.workspace = index[parent]?.workspace ?? ""
                cursor = parent
            }
            let stamp = try FileStamp.file(file)
            let logs = root.appending(path: "brain/\(id)/.system_generated/logs")
            let full = logs.appending(path: "transcript_full.jsonl")
            let transcript = try FileStamp.read(full) == nil ? logs.appending(path: "transcript.jsonl") : full
            var row = Session(
                id: SessionID(.agy, id), title: entry.title, preview: entry.preview, project: entry.workspace,
                updated: entry.last ?? stamp.date, created: entry.first,
                relation: parents[id] != nil ? .child : .main, byteCount: stamp.size, file: file, revision: [stamp]
            )
            if let textStamp = try FileStamp.read(transcript), textStamp.regular {
                try checkPath(transcript, under: root)
                row.parts.append(Segment(file: transcript))
                row.revision.append(textStamp)
                row.byteCount += textStamp.size
                try readLines(transcript, containing: ["USER_INPUT", "PLANNER_RESPONSE"]) { line, _ in
                    guard let record = try? jsonObject(line) else { return true }
                    if let (role, text) = agyMessage(record), role == .user, !text.isEmpty {
                        row.preview = text.abbreviated()
                        row.created = row.created ?? parseDate(record["created_at"])
                    }
                    if let model = record["model"] as? String { row.model = model }
                    return row.model.isEmpty
                }
            } else {
                row.transcriptWarning = "本机没有这条对话的 transcript.jsonl，当前仅有索引信息。"
            }
            sessions.append(row)
        }
        sessions = organize(sessions, parents: parents)
    }
}
