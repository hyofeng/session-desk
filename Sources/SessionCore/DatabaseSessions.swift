import Foundation

extension Database {
    func columns(in table: String) throws -> Set<String> {
        Set(try rows("SELECT name FROM pragma_table_info(?)", [table]).compactMap { $0["name"] })
    }
}

private func timestamp(_ value: String?) -> Date? {
    guard let value else { return nil }
    if let seconds = Double(value), seconds.isFinite { return parseDate(NSNumber(value: seconds)) }
    return parseDate(value)
}

private func milliseconds(_ raw: String?) -> Date? {
    guard let raw, let value = Double(raw), value.isFinite else { return nil }
    return Date(timeIntervalSince1970: value / 1_000)
}

extension SessionStore {
    func databaseSessions(revision: [FileStamp]) throws -> [Session] {
        let db = try Database(file)
        let metadata: [[String: String]]
        switch provider {
        case .mcode:
            metadata = try db.rows("""
                SELECT session_id AS id, title, workspace_dir AS directory,
                       created_at_ms AS created, updated_at_ms AS updated
                FROM local_runtime_sessions
                WHERE visibility <> 'hidden' AND archived = 0 AND parent_session_id IS NULL
                  AND session_kind NOT IN ('peek', 'channel', 'cron')
                """)
        case .zcode:
            metadata = try db.rows("""
                SELECT id, title, directory, time_created AS created, time_updated AS updated
                FROM session WHERE time_deleted IS NULL
                AND ((parent_id IS NULL AND task_type = 'interactive') OR task_type IN ('fork', 'workflow_parent'))
                """)
        case .hermes: metadata = try hermesSessions(db)
        case .opencode: metadata = try openCodeSessions(db)
        default: throw LibraryError("不支持的数据库来源")
        }
        return try metadata.map { row in
            let parse = provider == .hermes ? timestamp : milliseconds
            let chat = Conversation(id: row["id"] ?? "", title: row["title"] ?? "",
                                    preview: row["preview"] ?? "", project: row["directory"] ?? "",
                                    model: row["model"] ?? "", created: parse(row["created"]), updated: parse(row["updated"]))
            return try chat.session(self, revision: revision)
        }
    }

    func databaseTranscript(_ id: String) throws -> Transcript {
        let db = try Database(file)
        switch provider {
        case .mcode: return try miniMaxMessages(db, id: id)
        case .hermes: return try hermesMessages(db, id: id)
        case .zcode: return try partsMessages(db, id: id, zcode: true)
        case .opencode:
            if try preferV2(db, id: id) { return try openCodeV2(db, id: id) }
            return try partsMessages(db, id: id, zcode: false)
        default: throw LibraryError("不支持的数据库来源")
        }
    }

    private func miniMaxMessages(_ db: Database, id: String) throws -> Transcript {
        let hasMigration = try db.hasTable("local_runtime_message_row_migrations")
        let migrated: Bool
        if hasMigration {
            migrated = try !db.rows("SELECT 1 FROM local_runtime_message_row_migrations WHERE session_id = ?", [id]).isEmpty
        } else {
            migrated = try !db.hasTable("local_runtime_messages") && db.hasTable("local_runtime_message_rows")
        }
        let rows: [[String: String]]
        if migrated {
            rows = try db.rows("""
                SELECT role, data_json, created_at_ms FROM local_runtime_message_rows
                WHERE session_id = ? AND role IN ('user','assistant') ORDER BY id
                """, [id])
        } else {
            rows = try db.rows("""
                SELECT json_extract(entry.value,'$.role') AS role, entry.value AS data_json
                FROM local_runtime_messages, json_each(display_messages_json) AS entry
                WHERE session_id = ? ORDER BY entry.key
                """, [id])
        }
        var chat = Conversation()
        for row in rows {
            try Task.checkCancellation()
            let data = try jsonObject(Data((row["data_json"] ?? "").utf8))
            let date = milliseconds(row["created_at_ms"]) ?? parseDate(data["timestamp"] ?? data["created_at"])
            chat.add(row["role"], data["msg_content"], at: date)
        }
        return chat.transcript
    }

    private func hermesSessions(_ db: Database) throws -> [[String: String]] {
        let columns = try db.columns(in: "sessions")
        func choose(_ keys: String...) -> String {
            let supported = keys.filter { columns.contains($0) }
            if supported.count < 2 { return supported.first ?? "NULL" }
            return "COALESCE(" + supported.joined(separator: ", ") + ")"
        }
        // 版本之间的列名有变化，所有标识符来自本地常量。
        return try db.rows("""
            SELECT id, \(choose("title")) AS title, \(choose("cwd", "directory")) AS directory,
                   \(choose("model")) AS model, \(choose("started_at", "created_at")) AS created,
                   \(choose("last_activity_at", "ended_at", "updated_at")) AS updated
            FROM sessions ORDER BY rowid DESC
            """)
    }

    private func hermesMessages(_ db: Database, id: String) throws -> Transcript {
        let columns = try db.columns(in: "messages")
        let keys = ["timestamp", "display_metadata", "tool_call_id", "tool_calls", "tool_name"]
        let extra = keys.map { columns.contains($0) ? $0 : "NULL AS " + $0 }.joined(separator: ", ")
        var visibility = ""
        if columns.contains("active") {
            visibility = columns.contains("compacted") ? "AND (active = 1 OR compacted = 1)" : "AND active = 1"
        }
        let rows = try db.rows("""
            SELECT id, role, content, \(extra) FROM messages
            WHERE session_id = ? AND role IN ('user','assistant') \(visibility) ORDER BY id ASC
            """, [id])
        var chat = Conversation()
        var seen = Set<[String?]>()
        for row in rows {
            try Task.checkCancellation()
            if let metadata = row["display_metadata"] {
                var object: Any = metadata
                for _ in 0..<2 {
                    guard let json = object as? String,
                          let data = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
                    else { break }
                    object = data
                }
                if let only = (object as? Object)?["model_only"],
                   (only as? NSNumber)?.boolValue == true || (only as? String)?.isEmpty == false { continue }
            }
            let key = ["role", "content", "timestamp", "tool_call_id", "tool_calls", "tool_name"].map { row[$0] }
            guard seen.insert(key).inserted, let raw = row["content"] else { continue }
            let content: Any
            if raw.hasPrefix("\0json:") {
                content = try JSONSerialization.jsonObject(with: Data(raw.dropFirst(6).utf8), options: .fragmentsAllowed)
            } else { content = raw }
            chat.add(row["role"], content, at: timestamp(row["timestamp"]))
        }
        return chat.transcript
    }

    private func openCodeSessions(_ db: Database) throws -> [[String: String]] {
        var byID = [String: [String: String]]()
        let v2 = try db.hasTable("session_v2") && db.hasTable("session_message")
        var cutoff: Int64 = 0
        if v2 {
            let rows = try db.rows("""
                SELECT s.id, s.title, s.directory, s.time_created AS created,
                       MAX(s.time_updated, COALESCE(MAX(m.time_updated), s.time_updated)) AS updated
                FROM session_v2 s LEFT JOIN session_message m ON m.session_id = s.id GROUP BY s.id
                """)
            for row in rows { if let key = row["id"] { byID[key] = row } }
            if try db.hasTable("kv"),
               let value = try db.rows("""
                   SELECT value, MAX(COALESCE(time_created, 0), COALESCE(time_updated, 0)) AS stamp
                   FROM kv WHERE key = 'migration.v1-v2'
                   """).first,
               let json = value["value"], try jsonObject(Data(json.utf8)).string("phase") == "completed" {
                cutoff = Int64(value["stamp"] ?? "0") ?? 0
            }
        }
        if try db.hasTable("session") {
            for row in try db.rows("SELECT id, title, directory, time_created AS created, time_updated AS updated FROM session") {
                guard let key = row["id"] else { continue }
                let time = Int64(row["updated"] ?? "") ?? 0
                if v2 && time <= cutoff { continue }
                if let other = byID[key], time <= (Int64(other["updated"] ?? "") ?? 0) { continue }
                byID[key] = row
            }
        } else if !v2 { throw LibraryError("未识别 OpenCode 数据库表结构") }
        return Array(byID.values)
    }

    private func preferV2(_ db: Database, id: String) throws -> Bool {
        guard try db.hasTable("session_v2"), try db.hasTable("session_message"),
              try !db.rows("SELECT 1 FROM session_v2 WHERE id = ?", [id]).isEmpty else { return false }
        guard try db.hasTable("message") else { return true }
        let current = try db.rows("""
            SELECT MAX(MAX(time_created, time_updated)) AS ts FROM session_message WHERE session_id = ?
            """, [id]).first?["ts"].flatMap(Int64.init)
        var previous = try db.rows("SELECT MAX(time_created) AS ts FROM message WHERE session_id = ?", [id]).first?["ts"].flatMap(Int64.init)
        if try db.hasTable("part"),
           let partTime = try db.rows("SELECT MAX(time_created) AS ts FROM part WHERE session_id = ?", [id]).first?["ts"].flatMap(Int64.init) {
            previous = max(previous ?? 0, partTime)
        }
        guard let previous else { return true }
        return (current ?? 0) >= previous
    }

    private func partsMessages(_ db: Database, id: String, zcode: Bool) throws -> Transcript {
        let order = zcode ? "sequence" : "time_created, id"
        let time = zcode ? "NULL" : "time_created"
        let messages = try db.rows("SELECT id, data, \(time) AS ts FROM message WHERE session_id = ? ORDER BY \(order)", [id])
        let parts = try db.rows("SELECT message_id, data FROM part WHERE session_id = ? ORDER BY \(order)", [id])
        var groups = [String: [Object]]()
        for row in parts {
            if let key = row["message_id"], let data = row["data"] {
                groups[key, default: []].append(try jsonObject(Data(data.utf8)))
            }
        }
        var chat = Conversation()
        for row in messages {
            try Task.checkCancellation()
            guard let key = row["id"], let data = row["data"] else { continue }
            let info = try jsonObject(Data(data.utf8))
            let date = milliseconds(row["ts"]) ?? parseDate(info.object("time")["created"])
            chat.add(info.string("role"), visibleParts(groups[key] ?? []), at: date)
        }
        return chat.transcript
    }

    private func openCodeV2(_ db: Database, id: String) throws -> Transcript {
        let messages = try db.rows("""
            SELECT id, type, time_created, data FROM session_message
            WHERE session_id = ? ORDER BY seq, rowid
            """, [id])
        var split = [String: [Object]]()
        if try db.hasTable("session_part") {
            for row in try db.rows("""
                SELECT message_id, type, data FROM session_part WHERE session_id = ? ORDER BY message_id, ordinal
                """, [id]) {
                guard let key = row["message_id"], let raw = row["data"] else { continue }
                var part = try jsonObject(Data(raw.utf8))
                part["type"] = row["type"]
                split[key, default: []].append(part)
            }
        }
        var chat = Conversation()
        for row in messages {
            try Task.checkCancellation()
            guard let key = row["id"], let raw = row["data"] else { continue }
            let data = try jsonObject(Data(raw.utf8))
            let content: String
            if row["type"] == "user" {
                content = data.string("text") ?? userFacingText(data["content"])
            } else if let inline = data["content"] as? [Object] {
                content = visibleParts((split[key] ?? []) + inline)
            } else if let parts = split[key] {
                content = visibleParts(parts)
            } else { content = data.string("text") ?? "" }
            chat.add(row["type"], content, at: milliseconds(row["time_created"]))
        }
        return chat.transcript
    }
}

func visibleParts(_ parts: [Object]) -> String {
    userFacingText(parts.filter { $0.string("type") == "text" && $0["synthetic"] as? Bool != true && $0["ignored"] as? Bool != true })
}
