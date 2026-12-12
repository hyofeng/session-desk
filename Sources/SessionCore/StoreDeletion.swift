import Foundation

extension DeletionPlan {
    mutating func addStores(_ catalog: StoreCatalog, ids: Set<SessionID>) throws {
        let selected = catalog.sessions.filter { ids.contains($0.id) }.sorted { $0.id < $1.id }
        guard selected.count == ids.count else { throw LibraryError("会话来源已变化，请刷新后重试") }
        for row in selected {
            guard row.canDelete, let store = row.store, store.provider == row.provider,
                  try store.fingerprint() == row.revision else { throw LibraryError("会话已变化或需要由原客户端删除") }
            let id = row.id.value
            stores[row.id] = store
            var targets = [URL]()
            if store.kind == .database {
                guard row.provider == .opencode || row.provider == .hermes else { throw LibraryError("数据库只读") }
                retainedFiles += catalog.legacyCopies[id] ?? []
                try observeShared(store.file, under: store.root)
                for journal in store.dependencies { try observeShared(journal, under: store.root) }
            } else {
                guard validComponent(id) else { throw LibraryError("会话 ID 不能作为文件标识") }
                let file = store.file
                let folder = file.deletingLastPathComponent()
                switch row.provider {
                case .gemini:
                    if file.pathExtension == "jsonl" {
                        let legacy = file.deletingPathExtension().appendingPathExtension("json")
                        if try FileStamp.read(legacy) != nil {
                            try checkPath(legacy, under: store.root)
                            guard try jsonObject(Data(contentsOf: legacy)).string("sessionId") == id else {
                                throw LibraryError("同名旧版 Gemini 文件属于其他会话，已停止删除。")
                            }
                            targets.append(legacy)
                        }
                    }
                    targets.append(file)
                case .grokbuild:
                    guard folder.lastPathComponent == id, file.lastPathComponent == "summary.json" else {
                        throw LibraryError("Grok 会话目录与 ID 不一致")
                    }
                    targets.append(folder)
                case .pi:
                    targets.append(file)
                case .omp:
                    targets.append(file)
                    let artifacts = file.deletingPathExtension()
                    if try FileStamp.read(artifacts) != nil { targets.append(artifacts) }
                    targets += try files(in: folder, depth: 1) {
                        $0.lastPathComponent.hasPrefix(file.lastPathComponent + ".") && $0.pathExtension == "bak"
                    }
                case .openclaw:
                    let index = folder.appending(path: "sessions.json")
                    try observeShared(index, under: store.root)
                    if shared[index] != nil { _ = try jsonObject(Data(contentsOf: index)) }
                    targets.append(file)
                case .kimi:
                    let dir = folder.deletingLastPathComponent().deletingLastPathComponent()
                    guard id.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil,
                          dir.lastPathComponent == id, file.path == dir.appending(path: "agents/main/wire.jsonl").path,
                          dir.deletingLastPathComponent().deletingLastPathComponent().path == store.root.appending(path: "sessions").path else {
                        throw LibraryError("Kimi 会话目录与 ID 不一致")
                    }
                    try observeShared(store.root.appending(path: "session_index.jsonl"), under: store.root)
                    let marker = store.root.appending(path: "sessions/.index-dirty")
                    try checkPath(marker, under: store.root)
                    if let stamp = try FileStamp.read(marker), !stamp.directory { throw LibraryError("Kimi 索引标记目录无效") }
                    targets.append(dir)
                case .hermes:
                    targets.append(file)
                case .opencode:
                    guard file.deletingPathExtension().lastPathComponent == id else {
                        throw LibraryError("OpenCode 会话路径与 ID 不一致")
                    }
                    let messageRoot = store.root.appending(path: "message").appending(component: id)
                    if try FileStamp.read(messageRoot) != nil { targets.append(messageRoot) }
                    for message in store.dependencies where message.path.hasPrefix(messageRoot.path + "/") {
                        let messageID = message.deletingPathExtension().lastPathComponent
                        guard validComponent(messageID) else { throw LibraryError("OpenCode 消息 ID 无效") }
                        let parts = store.root.appending(path: "part").appending(component: messageID)
                        if try FileStamp.read(parts) != nil { targets.append(parts) }
                    }
                    let diff = store.root.appending(path: "session_diff").appending(component: id + ".json")
                    if try FileStamp.read(diff) != nil { targets.append(diff) }
                    targets.append(file)
                default: throw LibraryError("请在 \(row.client.name) 中删除会话")
                }
                for url in targets { try include(url, under: store.root) }
            }
            items.append(Removal(row.id, session: row, relation: row.relation, files: targets))
        }
    }

    private mutating func observeShared(_ url: URL, under root: URL) throws {
        try checkPath(url, under: root)
        if try FileStamp.read(url) != nil {
            shared[url] = try FileStamp.file(url)
            idle.insert(url)
        }
    }

    func deleteStores(_ provider: Provider) throws {
        let selected = stores.filter { $0.key.provider == provider }
        guard !selected.isEmpty, provider.canDelete else { throw LibraryError("不支持删除该来源") }
        let byDB = Dictionary(grouping: selected.filter { $0.value.kind == .database }, by: { $0.value.file })
        for (db, entries) in byDB {
            guard try FileStamp.file(db) == shared[db] else { throw LibraryError("数据库内容已变化") }
            try deleteRows(db, provider: provider, ids: entries.map(\.key.value))
        }

        let fileIDs = selected.keys.filter { selected[$0]?.kind != .database }.sorted()
        if provider == .openclaw {
            let groups = Dictionary(grouping: fileIDs) { selected[$0]?.file.deletingLastPathComponent() }
            for (directory, ids) in groups {
                guard let directory else { throw LibraryError("无法定位 OpenClaw 索引") }
                let index = directory.appending(path: "sessions.json")
                guard let expected = shared[index] else { continue }
                let idsToRemove = Set(ids.map(\.value))
                let paths = Set(ids.compactMap { selected[$0]?.file.path })
                let original = try jsonObject(Data(contentsOf: index))
                let kept = original.filter { _, value in
                    guard let entry = value as? Object else { return true }
                    return !idsToRemove.contains(entry.string("sessionId") ?? "") && !paths.contains(entry.string("sessionFile") ?? "")
                }
                if kept.count != original.count {
                    let data = try JSONSerialization.data(withJSONObject: kept, options: [.prettyPrinted, .sortedKeys])
                    guard try FileStamp.file(index) == expected else { throw LibraryError("OpenClaw 索引已变化") }
                    try data.write(to: index, options: .atomic)
                }
            }
        }
        var removed = Set<URL>()
        for item in items where fileIDs.contains(item.id) {
            guard let store = selected[item.id] else { throw LibraryError("删除目标发生变化") }
            for path in item.files where removed.insert(path).inserted {
                try checkPath(path, under: store.root)
                guard let expected = stamps[path], try FileStamp.read(path) == expected else {
                    throw LibraryError("文件发生变化，停止清理")
                }
                try FileManager.default.removeItem(at: path)
            }
        }
        if provider == .kimi, let root = selected.values.first?.root {
            let index = root.appending(path: "session_index.jsonl")
            try checkPath(index, under: root)
            guard try FileStamp.read(index) == shared[index] else { throw LibraryError("Kimi 会话索引已变化") }
            let markers = root.appending(path: "sessions/.index-dirty")
            try checkPath(markers, under: root)
            try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
            if shared[index] == nil { try Data().write(to: index, options: .withoutOverwriting) }
            let handle = try FileHandle(forUpdating: index)
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            if end > 0 {
                try handle.seek(toOffset: end - 1)
                let tail = try handle.read(upToCount: 1)
                try handle.seekToEnd()
                if tail?.last != 10 { try handle.write(contentsOf: Data([10])) }
            }
            for key in fileIDs {
                let data = try JSONSerialization.data(withJSONObject: ["sessionId": key.value, "deleted": true])
                try handle.write(contentsOf: data + Data([10]))
                let mark = markers.appending(component: "\(key.value).\(Int64(Date().timeIntervalSince1970 * 1000))")
                try Data().write(to: mark, options: .withoutOverwriting)
            }
        }
    }

    private func deleteRows(_ file: URL, provider: Provider, ids: [String]) throws {
        let db = try Database(file, writing: true)
        try db.transaction {
            for id in ids {
                var count = 0
                switch provider {
                case .hermes:
                    try db.execute("DELETE FROM messages WHERE session_id = ?", [id])
                    try db.execute("DELETE FROM sessions WHERE id = ?", [id])
                    count = db.changes
                case .opencode:
                    let childTables = ["session_part", "session_pending", "session_inbox", "instruction_entry",
                                       "instruction_state", "session_message", "part", "message"]
                    for table in childTables where try db.hasTable(table) {
                        try db.execute("DELETE FROM \(table) WHERE session_id = ?", [id])
                    }
                    if try db.hasTable("event_sequence") {
                        try db.execute("DELETE FROM event_sequence WHERE aggregate_id = ?", [id])
                    }
                    for table in ["session_v2", "session"] where try db.hasTable(table) {
                        try db.execute("DELETE FROM \(table) WHERE id = ?", [id])
                        count += db.changes
                    }
                default: throw LibraryError("数据库只读")
                }
                guard count > 0 else { throw LibraryError("找不到要删除的会话，已回滚该数据库的操作") }
            }
        }
    }
}
