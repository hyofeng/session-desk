import Foundation

extension SessionStore {
    func readPi() throws -> Conversation {
        var chat = Conversation()
        var version = 0
        var entries = [Object]()
        var nodes = [String: (parent: String?, index: Int)]()
        var leaf: String?
        let linear = provider == .openclaw
        try eachRecord(file) { row in
            let type = row.string("type")
            if version == 0 {
                if provider == .omp, type == "title" {
                    chat.title = row.string("title") ?? ""
                    return
                }
                guard type == "session", let id = row.string("id"), validComponent(id) else {
                    throw LibraryError("会话头缺失或 ID 无效")
                }
                version = row["version"] as? Int ?? 1
                guard version > 0 else { throw LibraryError("无法识别会话版本") }
                chat.id = id
                chat.project = row.string("cwd") ?? ""
                chat.observe(row["timestamp"])
                if provider == .omp && chat.title.isEmpty { chat.title = row.string("title") ?? "" }
                return
            }
            if type == "session_info" { chat.title = row.string("name") ?? "" }
            if !linear && version >= 2 {
                guard let id = row.string("id") else { return }
                nodes[id] = (row.string("parentId"), entries.count)
                leaf = id
            }
            entries.append(row)
        }

        var active = [Int]()
        if linear || version < 2 {
            active = Array(entries.indices)
        } else {
            // 最新节点沿 parentId 反向追溯。重复 ID 取最后一条，分支外的旧回答不参与搜索。
            var seen = Set<String>()
            while let id = leaf {
                guard seen.insert(id).inserted, let node = nodes[id] else {
                    chat.transcript.warnings.append("遇到缺失或循环的父节点，部分历史无法还原。")
                    break
                }
                active.append(node.index)
                leaf = node.parent
            }
            active.reverse()
        }
        for index in active {
            try Task.checkCancellation()
            let row = entries[index]
            if row.string("type") == "model_change" {
                chat.model = row.string("modelId") ?? row.string("model") ?? chat.model
            }
            guard row.string("type") == "message" else { continue }
            let message = row.object("message")
            chat.add(message.string("role"), message["content"], at: message["timestamp"] ?? row["timestamp"],
                     model: message.string("model"))
        }
        if provider == .openclaw, let index = dependencies.first {
            let entries = try jsonObject(Data(contentsOf: index))
            for case let entry as Object in entries.values where entry.string("sessionId") == chat.id {
                if let name = entry.string("displayName") { chat.title = name; break }
            }
        }
        return chat
    }

    func readKimi() throws -> Conversation? {
        guard let meta = dependencies.first else { throw LibraryError("找不到 Kimi 会话状态") }
        let info = try jsonObject(Data(contentsOf: meta))
        if info["archived"] as? Bool == true || info.object("custom").string("session_kind") == "child" { return nil }
        let folder = file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var chat = Conversation(id: folder.lastPathComponent, title: info.string("title") ?? "",
                                preview: info.string("lastPrompt") ?? "",
                                project: info.string("cwd") ?? info.string("workDir") ?? info.object("custom").string("cwd") ?? "",
                                created: parseDate(info["createdAt"]), updated: parseDate(info["updatedAt"]))
        struct Branch {
            var start: Int
            var end: Int
            var parent: String?
            var line = 0
        }
        var branches = [String: Branch]()
        var current = "main"
        var segment = Branch(start: 0, end: 0)
        var records = [Object]()
        try eachRecord(file) { event in
            if event.string("type") == "agent.switched" {
                let base = event.object("base")
                guard let name = event.string("branch"), let parent = base.string("branch"),
                      let limit = base["line"] as? Int, limit >= 0 else { throw LibraryError("Kimi 分支信息无效") }
                segment.end = records.count
                branches[current] = segment
                current = name
                segment = Branch(start: records.count + 1, end: 0, parent: parent, line: limit)
            }
            records.append(event)
        }
        segment.end = records.count
        branches[current] = segment
        var visited = Set<String>()
        var limit = records.count
        var ranges = [Range<Int>]()
        while true {
            guard visited.insert(current).inserted, let segment = branches[current] else {
                throw LibraryError("Kimi 分支存在循环或缺少父分支")
            }
            let end = min(segment.end, limit)
            if end > segment.start { ranges.append(segment.start..<end) }
            guard let parent = segment.parent else { break }
            current = parent
            limit = segment.line
        }
        let active = ranges.reversed().flatMap { $0 }
        let committed = ["agent.message.appended", "human.agent.message.appended"]
        let preferHuman = active.contains { committed.contains(records[$0].string("type") ?? "") }
        for index in active {
            try Task.checkCancellation()
            let record = records[index]
            let type = record.string("type") ?? ""
            if preferHuman ? !committed.contains(type) : type != "context.append_message" { continue }
            let event = preferHuman ? record.object("message") : record
            let raw = event.object("message")
            let meta = event.object("meta")
            let origin = meta.object("origin").string("kind") ?? raw.object("origin").string("kind")
            if let origin, ["injection", "system_trigger", "retry", "compaction_summary"].contains(origin) { continue }
            chat.add(raw.string("role"), raw["content"], at: record["time"], model: meta.object("model").string("model"))
        }
        return chat
    }

    func readAntigravity() throws -> Conversation? {
        let dir = file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var chat = Conversation(id: dir.lastPathComponent)
        let database = root.appending(path: "conversation_summaries.db")
        if try FileStamp.read(database)?.regular == true {
            let db = try Database(database)
            if let row = try db.rows("SELECT title, workspace_uris FROM conversation_summaries WHERE conversation_id = ?", [chat.id]).first {
                chat.title = row["title"] ?? ""
                if let raw = row["workspace_uris"], !raw.trimmed.isEmpty {
                    let paths = try JSONDecoder().decode([String].self, from: Data(raw.utf8))
                    chat.project = paths.compactMap { URL(string: $0) }.first(where: \.isFileURL)?.path ?? ""
                }
            }
        }
        try readAntigravitySteps(file) { row in
            if let (role, text) = agyMessage(row) {
                chat.add(role == .user ? "user" : "assistant", text, at: row["created_at"], model: row.string("model"))
            }
        }
        return chat.transcript.messages.isEmpty ? nil : chat
    }
}

func readAntigravitySteps(_ file: URL, visit: (Object) -> Void) throws {
    var steps = [Int: Object]()
    try readLines(file, containing: ["USER_INPUT", "PLANNER_RESPONSE"]) { line, number in
        guard let row = try? jsonObject(line) else {
            if line.last != 10 { return false }
            throw LibraryError("Antigravity 第 \(number) 行无效")
        }
        steps[row["step_index"] as? Int ?? number] = row
        return true
    }
    for key in steps.keys.sorted() {
        if let row = steps[key] { visit(row) }
    }
}
