import CSessionStream
import Foundation

extension SessionStore {
    func readBuddy() throws -> Conversation? {
        var chat = Conversation()
        try eachRecord(file) { event in
            if chat.id.isEmpty { chat.id = event.string("sessionId") ?? "" }
            if chat.project.isEmpty { chat.project = event.string("cwd") ?? "" }
            chat.observe(event["timestamp"])
            if event.string("type") == "ai-title", let name = event.string("aiTitle") { chat.title = name }
            guard event.string("type") == "message", event.object("providerData")["isMeta"] as? Bool != true else { return }
            var text = userFacingText(event["content"])
            if provider == .workbuddy, event.string("role") == "user",
               let start = text.range(of: "<user_query>", options: .backwards) {
                let body = text[start.upperBound...]
                text = String(body[..<(body.range(of: "</user_query>")?.lowerBound ?? body.endIndex)])
            }
            chat.add(event.string("role"), text, at: event["timestamp"], model: event.object("providerData").string("model"))
        }
        if chat.id.isEmpty { chat.id = file.deletingPathExtension().lastPathComponent }
        if chat.preview.isEmpty, provider == .workbuddy { return nil }
        if chat.preview.isEmpty { chat.preview = chat.transcript.messages.first?.text.abbreviated() ?? "" }
        return chat.transcript.messages.isEmpty ? nil : chat
    }

    func readQoder() throws -> Conversation {
        let id = file.deletingPathExtension().lastPathComponent
        var chat = Conversation(id: id)
        var firstProject = ""
        try readClaudeRecords(file) { row in
            if let cwd = row.string("cwd") {
                if firstProject.isEmpty { firstProject = cwd }
                if chat.project.isEmpty && row.string("sessionId") == id { chat.project = cwd }
            }
            if row.string("type") == "custom-title", let title = row.string("customTitle") { chat.title = title }
            if let (role, text) = claudeMessage(row) {
                chat.add(role == .user ? "user" : "assistant", text, at: row["timestamp"], model: row.object("message").string("model"))
            }
            return true
        }
        if chat.project.isEmpty { chat.project = firstProject }
        return chat
    }

    func readCopilot() throws -> Conversation {
        var info = [String: String]()
        if let workspace = dependencies.first {
            let bytes = try Data(contentsOf: workspace)
            let ok = bytes.withUnsafeBytes { raw in
                withUnsafeMutablePointer(to: &info) { context in
                    sd_read_yaml(raw.baseAddress, raw.count, context) { context, key, value in
                        guard let context, let key, let value else { return }
                        let fields = context.assumingMemoryBound(to: [String: String].self)
                        let name = String(cString: key)
                        let text = String(cString: value).trimmed
                        if !text.isEmpty { fields.pointee[name] = text }
                    }
                }
            }
            guard ok == 1 else { throw LibraryError("Copilot workspace.yaml 不是有效映射") }
        }
        var chat = Conversation(id: info["id"] ?? "", title: info["name"] ?? "",
                                preview: info["summary"] ?? "", project: info["cwd"] ?? "",
                                created: parseDate(info["created_at"]), updated: parseDate(info["updated_at"]))
        try eachRecord(file) { event in
            let data = event.object("data")
            if data["parentToolCallId"] != nil && !(data["parentToolCallId"] is NSNull) { return }
            chat.observe(event["timestamp"])
            switch event.string("type") {
            case "session.start":
                if chat.id.isEmpty { chat.id = data.string("sessionId") ?? "" }
                if chat.project.isEmpty { chat.project = data.object("context").string("cwd") ?? "" }
                chat.observe(data["startTime"])
            case "user.message":
                if chat.title.isEmpty { chat.title = data.string("content")?.abbreviated() ?? "" }
                chat.add("user", data["content"], at: event["timestamp"])
            case "assistant.message":
                chat.add("assistant", data["content"], at: event["timestamp"], model: data.string("model"))
            case "session.usage_record":
                if let model = data.object("usage").string("model") { chat.model = model }
            default: break
            }
        }
        if chat.id.isEmpty { chat.id = file.deletingLastPathComponent().lastPathComponent }
        return chat
    }

    func readDeepSeek() throws -> Conversation {
        var chat = Conversation()
        var seen = Set<String>()
        var size = 0
        var limit = Int.max
        if file.pathExtension == "zstd" {
            guard try FileStamp.file(file).size <= 128 * 1024 * 1024 else { throw LibraryError("DeepSeek 日志超过 128 MB") }
            let bytes = try Data(contentsOf: file)
            limit = bytes.withUnsafeBytes { sd_complete_frames($0.baseAddress, $0.count) }
            guard limit > 0, limit <= bytes.count else { throw LibraryError("没有可读的 DeepSeek 压缩帧") }
            if limit != bytes.count { chat.transcript.warnings.append("最后一个压缩帧尚未写完，已显示完整帧。") }
        }
        try readLines(file, compressedLimit: limit) { bytes, number in
            size += bytes.count
            guard size <= 128 * 1024 * 1024 else { throw LibraryError("DeepSeek Harness 会话解压后超过 128 MB") }
            guard bytes.last == 10 else {
                chat.transcript.warnings.append("记录尾部尚未写完")
                return false
            }
            let row = try jsonObject(bytes)
            if number == 1 {
                guard let kind = row.string("type"), ["session", "header"].contains(kind),
                      let id = row.string("id") else { throw LibraryError("缺少 DeepSeek 会话头") }
                chat.id = id
                chat.project = row.string("cwd") ?? ""
                chat.observe(row["createdAt"])
                return true
            }
            guard row.object("surfaceOp").string("op") != "replace" else { return true }
            let data = row.object("data")
            let message: Object
            let role: String
            switch row.string("type") {
            case "user/message":
                if let kind = data.object("source").string("kind"), kind != "user" { return true }
                message = data
                role = "user"
            case "assistant/message":
                message = data.object("message")
                role = "assistant"
            default: return true
            }
            if let id = message.string("id"), !seen.insert(id).inserted { return true }
            chat.add(role, message["content"], at: row["time"], model: message.object("source").string("model"))
            return true
        }
        return chat
    }

    func readGrok() throws -> Conversation {
        let summary = try jsonObject(Data(contentsOf: file))
        let info = summary.object("info")
        guard let id = info.string("id") else { throw LibraryError("无法读取 Grok 会话 ID") }
        var chat = Conversation(id: id, title: summary.string("generated_title") ?? summary.string("session_summary") ?? "",
                                preview: summary.string("session_summary") ?? "", project: info.string("cwd") ?? "",
                                created: parseDate(summary["created_at"]), updated: parseDate(summary["last_active_at"] ?? summary["updated_at"]))
        if let history = dependencies.first {
            try eachRecord(history) { row in
                chat.add(row.string("type"), row["content"], at: row["timestamp"] ?? row["ts"])
            }
        } else {
            chat.transcript.warnings.append("没有找到 Grok 的 chat_history.jsonl")
        }
        return chat
    }

    func readGemini() throws -> Conversation {
        var metadata = Object()
        var messages = [Object]()
        var indices = [String: Int]()
        func upsert(_ item: Object) {
            guard let id = item.string("id") else { return }
            if let index = indices[id] {
                messages[index] = item
            } else {
                indices[id] = messages.count
                messages.append(item)
            }
        }
        if file.pathExtension == "json" {
            metadata = try jsonObject(Data(contentsOf: file))
            messages = metadata["messages"] as? [Object] ?? []
        } else {
            try eachRecord(file) { event in
                if let id = event.string("$rewindTo") {
                    let position = indices[id] ?? 0
                    messages.removeSubrange(position...)
                    indices = indices.filter { $0.value < position }
                } else if event.string("id") != nil {
                    upsert(event)
                } else {
                    var update = event["$set"] as? Object ?? event
                    if let records = update.removeValue(forKey: "messages") as? [Object] {
                        if event["$set"] != nil { messages.removeAll(); indices.removeAll() }
                        records.forEach(upsert)
                    }
                    metadata.merge(update) { _, value in value }
                }
            }
        }
        guard let id = metadata.string("sessionId") else { throw LibraryError("没有找到 Gemini CLI 会话 ID") }
        var chat = Conversation(id: id, title: metadata.string("summary") ?? "",
                                created: parseDate(metadata["startTime"]), updated: parseDate(metadata["lastUpdated"]))
        if let marker = dependencies.first { chat.project = try String(contentsOf: marker, encoding: .utf8).trimmed }
        for row in messages {
            let text = userFacingText(row["content"])
            switch row.string("type") {
            case "user":
                guard !text.hasPrefix("<session_context>"), !text.hasPrefix("<hook_context>") else { continue }
                if chat.title.isEmpty, !text.hasPrefix("/"), !text.hasPrefix("?") { chat.title = text.abbreviated() }
                chat.add("user", text, at: row["timestamp"])
            case "gemini": chat.add("assistant", text, at: row["timestamp"], model: row.string("model"))
            default: continue
            }
        }
        return chat
    }
}
