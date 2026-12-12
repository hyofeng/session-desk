import Foundation

extension Locations {
    func openCodeFileStores(storage: URL) throws -> [SessionStore] {
        var stores = [SessionStore]()
        for file in try files(in: storage.appending(path: "session"), matching: { $0.pathExtension == "json" }) {
            let sessionID = file.deletingPathExtension().lastPathComponent
            guard validComponent(sessionID) else { throw LibraryError("OpenCode 文件名无效") }
            let folder = storage.appending(path: "message").appending(component: sessionID)
            try checkPath(folder, under: storage)
            let messages = try files(in: folder) { $0.pathExtension == "json" }
            var dependencies = messages
            for message in messages {
                let id = message.deletingPathExtension().lastPathComponent
                guard validComponent(id) else { throw LibraryError("OpenCode 消息文件名无效") }
                let directory = storage.appending(path: "part").appending(component: id)
                try checkPath(directory, under: storage)
                dependencies += try files(in: directory) { $0.pathExtension == "json" }
            }
            stores.append(SessionStore(provider: .opencode, root: storage, file: file,
                                       kind: .openCodeFiles, dependencies: dependencies))
        }
        return stores
    }
}

extension SessionStore {
    func readOpenCodeFiles() throws -> Conversation {
        let info = try jsonObject(Data(contentsOf: file))
        guard let id = info.string("id"), id == file.deletingPathExtension().lastPathComponent else {
            throw LibraryError("OpenCode 会话文件与 ID 不一致")
        }
        let time = info.object("time")
        var chat = Conversation(id: id, title: info.string("title") ?? "", project: info.string("directory") ?? "",
                                created: parseDate(time["created"]), updated: parseDate(time["updated"]))
        var parts = [String: [Object]]()
        var messages = [(time: Date, id: String, value: Object)]()
        let prefix = root.appending(path: "message").path + "/"
        for url in dependencies {
            try Task.checkCancellation()
            let value = try jsonObject(Data(contentsOf: url))
            if let owner = value.string("sessionID"), owner != id { throw LibraryError("OpenCode 记录属于其他会话") }
            if url.path.hasPrefix(prefix) {
                guard let key = value.string("id"), key == url.deletingPathExtension().lastPathComponent else {
                    throw LibraryError("OpenCode 消息路径与 ID 不一致")
                }
                let created = parseDate(value.object("time")["created"]) ?? .distantPast
                messages.append((created, key, value))
            } else {
                let key = url.deletingLastPathComponent().lastPathComponent
                if let parent = value.string("messageID"), key != parent { throw LibraryError("OpenCode 消息片段错位") }
                parts[key, default: []].append(value)
            }
        }
        messages.sort { ($0.time, $0.id) < ($1.time, $1.id) }
        for message in messages {
            chat.add(message.value.string("role"), visibleParts(parts[message.id] ?? []),
                     at: message.time == .distantPast ? nil : message.time, model: message.value.string("modelID"))
        }
        return chat
    }

    func readHermesFile() throws -> Conversation? {
        var chat = Conversation()
        var sawSession = false
        func read(_ row: Object) {
            let time = row["timestamp"] ?? row["ts"]
            chat.observe(time)
            if row.string("type") == "session" || row.string("type") == "init" {
                sawSession = true
                chat.id = row.string("id") ?? row.string("sessionId") ?? ""
                chat.title = row.string("title") ?? ""
                chat.project = row.string("cwd") ?? row.string("directory") ?? ""
            } else {
                let message = row["message"] as? Object ?? row
                chat.add(message.string("role"), message["content"], at: time ?? message["ts"], model: message.string("model"))
            }
        }
        if file.pathExtension == "json", let data = try? jsonObject(Data(contentsOf: file)), let records = data["messages"] as? [Object] {
            chat.id = data.string("id") ?? data.string("session_id") ?? ""
            chat.title = data.string("title") ?? ""
            chat.project = data.string("cwd") ?? data.string("directory") ?? ""
            records.forEach(read)
        } else {
            try eachRecord(file, read)
        }
        if chat.id.isEmpty { chat.id = file.deletingPathExtension().lastPathComponent }
        return sawSession || !chat.transcript.messages.isEmpty ? chat : nil
    }
}
