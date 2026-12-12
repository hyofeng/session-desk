import Foundation

func cleanPrompt(_ raw: String) -> String {
    var text = raw.trimmed
    // 只去掉开头完整的客户端注入块，保留正文里用户引用的相同标签。
    let injected = ["recommended_plugins", "environment_context", "INSTRUCTIONS",
                    "external_codex_apps_open_page", "current_time_reminder"]
    while let tag = injected.first(where: { text.hasPrefix("<" + $0 + ">") }),
          let closing = text.range(of: "</" + tag + ">") {
        text = String(text[closing.upperBound...]).trimmed
    }
    if ["# AGENTS.md instructions", "## Skills\n", "<INSTRUCTIONS>", "<environment_context>",
        "<subagent_notification>", "<turn_aborted>", "<system-reminder>"].contains(where: text.hasPrefix) {
        return ""
    }
    let replyTag = "send_user_message_question_reply"
    if text.hasPrefix("<\(replyTag)>"),
       let payload = text.components(separatedBy: "</\(replyTag)>").first?.dropFirst(replyTag.count + 2),
       let replies = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [Object] {
        return replies.compactMap { $0["answer"] as? String }.joined(separator: "\n")
    }
    return text
}

private func codexBody(_ source: Any?, user: Bool) -> String {
    if let items = source as? [Any] {
        return items.map { codexBody($0, user: user) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
    if let item = source as? Object {
        if let type = item["type"] as? String, ["input_image", "image"].contains(type) {
            return "〔图片〕"
        }
        return codexBody(item["text"] ?? item["content"] ?? item["message"], user: user)
    }
    guard let text = source as? String else { return "" }
    return user ? cleanPrompt(text) : text.trimmed
}

func claudeMessage(_ row: Object) -> (Message.Role, String)? {
    guard let type = row["type"] as? String, type == "user" || type == "assistant",
          row["isMeta"] as? Bool != true, row["isSidechain"] as? Bool != true,
          let message = row["message"] as? Object else { return nil }
    let content = message["content"]
    let text: String
    if let parts = content as? [Object] {
        text = parts.compactMap { item -> String? in
            switch item["type"] as? String {
            case "text": item["text"] as? String
            case "image": "〔图片〕"
            default: nil
            }
        }.joined(separator: "\n").trimmed
    } else {
        text = (content as? String ?? "").trimmed
    }
    guard !text.isEmpty else { return nil }
    return (type == "user" ? .user : .assistant, text)
}

func agyMessage(_ row: Object) -> (Message.Role, String)? {
    guard let content = row["content"] as? String else { return nil }
    switch row["type"] as? String {
    case "USER_INPUT":
        guard let start = content.range(of: "<USER_REQUEST>"),
              let end = content.range(of: "</USER_REQUEST>", range: start.upperBound..<content.endIndex) else {
            return (.user, content.trimmed)
        }
        return (.user, String(content[start.upperBound..<end.lowerBound]).trimmed)
    case "PLANNER_RESPONSE": return (.assistant, content.trimmed)
    default: return nil
    }
}

extension Transcript {
    public static func read(_ session: Session) throws -> Self {
        if let store = session.store { return try store.read(session.id.value) }
        var result = Self()
        if let warning = session.transcriptWarning { result.warnings.append(warning) }
        for part in session.parts {
            try Task.checkCancellation()
            switch session.provider {
            case .codex:
                try result.appendCodex(part)
            case .claude:
                try readClaudeRecords(part.file, messagesOnly: true) { record in
                    if let (role, text) = claudeMessage(record) {
                        result.append(role, text, record["timestamp"])
                    }
                    return true
                }
            case .agy:
                try readAntigravitySteps(part.file) { row in
                    if let (role, text) = agyMessage(row) {
                        result.append(role, text, row["created_at"])
                    }
                }
            default: throw LibraryError("找不到对应的会话读取器")
            }
        }
        return result
    }

    private mutating func append(_ role: Message.Role, _ text: String, _ timestamp: Any?) {
        if !text.isEmpty {
            messages.append(Message(id: messages.count, role: role, text: text, time: parseDate(timestamp)))
        }
    }

    private mutating func appendCodex(_ part: Segment) throws {
        var legacy = [(Message.Role, String, Any?)]()
        let initial = messages.count
        var corrupt = 0
        do {
            try readLines(part.file, endByte: part.endByte, endOrdinal: part.endOrdinal, messagesOnly: true) { data, _ in
                guard let row = try? jsonObject(data) else {
                    corrupt += 1
                    return true
                }
                let payload = row["payload"] as? Object
                let kind = payload?["type"] as? String
                switch row["type"] as? String {
                case "response_item" where kind == "message":
                    guard let payload, let role = payload["role"] as? String,
                          role == "user" || role == "assistant" else { return true }
                    let user = role == "user"
                    let progress = payload["phase"] as? String == "commentary"
                    let text = codexBody(payload["content"], user: user)
                    append(user ? .user : (progress ? .progress : .assistant), text, row["timestamp"])
                case "event_msg" where kind == "user_message" || kind == "agent_message":
                    let user = kind == "user_message"
                    let body = codexBody(payload?["message"] ?? payload?["content"], user: user)
                    legacy.append((user ? .user : .assistant, body, row["timestamp"]))
                default:
                    if let role = row["role"] as? String, role == "user" || role == "assistant" {
                        let text = codexBody(row["text"] ?? row["content"] ?? row["message"], user: role == "user")
                        append(role == "user" ? .user : .assistant, text, row["timestamp"])
                    }
                }
                return true
            }
        } catch let error as LibraryError where part.endOrdinal != nil {
            warnings.append(error.reason + "，该段仅显示边界内能确认的消息。")
        }
        // 同一 rollout 中两套事件并存时，response_item 是完整正文，避免重复。
        if messages.count == initial {
            for (role, text, time) in legacy { append(role, text, time) }
        }
        if corrupt > 0 { warnings.append("有 \(corrupt) 条消息无法解析，可能仍在写入。") }
    }
}
