import Foundation
#if os(Windows)
import CSessionStream
#else
import Darwin
#endif

// 仅定位原生 protobuf map 的长度字段。保留的条目逐字节透传，不重新编码未知字段。
private struct SummaryFields {
    let data: Data
    var position = 0

    mutating func integer() throws -> Int {
        var value = 0
        for shift in stride(from: 0, through: 56, by: 7) {
            guard position < data.count else { break }
            let byte = data[position]
            position += 1
            value |= Int(byte & 127) << shift
            if byte < 128 { return value }
        }
        throw LibraryError("Antigravity 摘要缓存的长度字段已损坏")
    }

    mutating func field(_ number: Int) throws -> Data {
        guard try integer() == (number << 3 | 2) else { throw LibraryError("无法识别 Antigravity 摘要缓存的结构") }
        let length = try integer()
        guard length <= data.count - position else { throw LibraryError("Antigravity 摘要缓存长度异常") }
        defer { position += length }
        return data.subdata(in: position..<(position + length))
    }
}

func filterSummaryCache(_ data: Data, removing ids: Set<String>) throws -> Data {
    var fields = SummaryFields(data: data)
    var kept = Data()
    while fields.position < data.count {
        let start = fields.position
        var entry = SummaryFields(data: try fields.field(1))
        guard let id = String(data: try entry.field(1), encoding: .utf8) else {
            throw LibraryError("Antigravity 摘要缓存包含无效 ID")
        }
        _ = try entry.field(2)
        guard entry.position == entry.data.count else { throw LibraryError("Antigravity 摘要缓存存在未知字段") }
        if !ids.contains(id) { kept.append(data[start..<fields.position]) }
    }
    return kept
}

func filterLines(_ data: Data, removing shouldRemove: (Data) -> Bool) -> Data {
    var result = Data()
    var start = data.startIndex
    result.reserveCapacity(data.count)
    while start < data.endIndex {
        let end = data[start...].firstIndex(of: 10).map { $0 + 1 } ?? data.endIndex
        let line = data[start..<end]
        if !shouldRemove(line) { result.append(line) }
        start = end
    }
    return result
}

extension DeletionPlan {
    func agyChanges(_ locations: Locations) throws -> [URL: Data] {
        var updates = [URL: Data]()
        for (root, ids) in [(locations.agy, agyIDs), (locations.ide, mirrorIDs)] where !ids.isEmpty {
            for name in ["history.jsonl", "cache/last_conversations.json", "jetbox_summaries_proto.pb"] {
                let url = root.appending(path: name)
                guard let stamp = shared[url] else { continue }
                let data = try Data(contentsOf: url)
                guard try FileStamp.file(url) == stamp else { throw LibraryError("Antigravity 索引已改变，请刷新") }
                let updated: Data
                switch name {
                case "history.jsonl":
                    updated = filterLines(data) { line in
                        guard let id = (try? jsonObject(line))?["conversationId"] as? String else { return false }
                        return ids.contains(id)
                    }
                case "cache/last_conversations.json":
                    let original = try jsonObject(data)
                    let cache = original.filter { !ids.contains($0.value as? String ?? "") }
                    if original.count == cache.count { continue }
                    updated = try JSONSerialization.data(withJSONObject: cache, options: [.prettyPrinted, .sortedKeys]) + Data([10])
                default:
                    updated = try filterSummaryCache(data, removing: ids)
                }
                if data != updated { updates[url] = updated }
            }
        }
        return updates
    }

    func deleteAgy(_ locations: Locations) throws {
        #if os(Windows)
        var locks = [UnsafeMutableRawPointer]()
        defer { for handle in locks { sd_windows_unlock(handle) } }
        #else
        var locks = [Int32]()
        defer { for fd in locks { close(fd) } }
        #endif
        for id in agyIDs {
            let path = locations.agy.appending(path: "presence/\(id).lock")
            guard try FileStamp.read(path) == stamps[path] else { throw LibraryError("Antigravity 占用状态已变化") }
            guard stamps[path] != nil else { continue }
            #if os(Windows)
            guard let handle = sd_windows_lock(path.diskPath) else {
                throw LibraryError("Antigravity 正在使用该会话，或无法取得文件锁。")
            }
            locks.append(handle)
            #else
            let fd = open(path.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { throw LibraryError("无法打开 Antigravity 占用锁") }
            locks.append(fd)
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                throw LibraryError("Antigravity 正在使用该会话，请先正常关闭对应对话。")
            }
            #endif
        }
        let updates = try agyChanges(locations)
        var staged = [URL: URL]()
        defer { for file in staged.values { try? FileManager.default.removeItem(at: file) } }
        for (source, bytes) in updates {
            let temp = source.deletingLastPathComponent().appending(path: ".session-desk-\(UUID().uuidString)")
            #if os(Windows)
            try bytes.write(to: temp, options: .withoutOverwriting)
            staged[source] = temp
            #else
            guard FileManager.default.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw LibraryError("无法准备 Antigravity 索引更新")
            }
            staged[source] = temp
            try bytes.write(to: temp)
            let attrs = try FileManager.default.attributesOfItem(atPath: source.path)
            if let mode = attrs[.posixPermissions] {
                try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: temp.path)
            }
            #endif
        }
        let targets = [(locations.agy, agyIDs), (locations.ide, mirrorIDs)]
        var databases = [Database]()
        for (root, ids) in targets where !ids.isEmpty {
            let url = root.appending(path: "conversation_summaries.db")
            if shared[url] == nil { continue }
            let database = try Database(url, writing: true)
            databases.append(database)
            try database.execute("BEGIN IMMEDIATE")
            for table in ["conversation_summaries", "conversations_fts", "conversation_parents"] where try database.hasTable(table) {
                for id in ids {
                    try database.execute("DELETE FROM \(table) WHERE conversation_id = ?", [id])
                }
            }
        }
        for (url, _) in staged {
            guard try FileStamp.file(url) == shared[url] else { throw LibraryError("准备期间 Antigravity 索引已变化") }
        }
        for database in databases { try database.execute("COMMIT") }
        for item in items where item.id.provider == .agy {
            for file in item.files {
                guard try FileStamp.read(file) == stamps[file] else { throw LibraryError("Antigravity 文件已变化，停止清理") }
                try FileManager.default.removeItem(at: file)
            }
        }
        for (url, temp) in staged {
            #if os(Windows)
            let replaced = sd_windows_replace(temp.diskPath, url.diskPath) == 1
            #else
            let replaced = rename(temp.path, url.path) == 0
            #endif
            guard replaced else { throw LibraryError("更新 Antigravity 索引失败\n\(url.path)") }
        }
    }
}
