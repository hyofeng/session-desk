import Foundation

struct Rollout {
    struct Base {
        let fileID: String
        let endOrdinal: Int
        let endByte: Int
    }
    let file: URL
    let stamp: FileStamp
    let id: String
    let fileID: String
    let project: String
    let relation: Relation
    let parent: String?
    let fork: String?
    let base: Base?
    let created: Date?
    let archived: Bool

    init(url: URL, stamp: FileStamp, archived: Bool) throws {
        var meta: Object?
        var reviewedID: String?
        try readLines(url, containing: ["session_meta", "Reviewed Codex session id:"]) { line, _ in
            if meta == nil {
                guard let row = try? jsonObject(line), row["type"] as? String == "session_meta",
                      let payload = row["payload"] as? Object else { return true }
                meta = payload
                let sub = (payload["source"] as? Object)?["subagent"] as? Object
                return sub?["other"] as? String == "guardian" &&
                    (payload["parent_thread_id"] as? String)?.isSessionID != true
            }
            let text = String(decoding: line, as: UTF8.self)
            if let match = text.firstMatch(of: /Reviewed Codex session id:\s*([a-f0-9-]{36})/),
               String(match.1).isSessionID {
                reviewedID = String(match.1)
                return false
            }
            return true
        }
        guard let meta, let id = meta["id"] as? String, id.isSessionID else {
            throw LibraryError("无法识别 Codex 会话\n\(url.lastPathComponent)")
        }
        self.id = id
        self.file = url
        self.stamp = stamp
        self.archived = archived
        let nameID = String(url.lastPathComponent.split(separator: ".").first?.suffix(36) ?? "")
        fileID = nameID.isSessionID ? nameID : id
        project = meta["cwd"] as? String ?? ""
        created = parseDate(meta["timestamp"])
        let source = meta["source"] as? Object
        let sub = source?["subagent"] as? Object
        fork = meta["forked_from_id"] as? String
        let declared = meta["parent_thread_id"] as? String
        if meta["attached_thread"] as? Bool == true, let fork, fork.isSessionID {
            relation = .side
            parent = fork
        } else if let spawn = sub?["thread_spawn"] as? Object {
            relation = .child
            parent = spawn["parent_thread_id"] as? String ?? declared
        } else if sub?["other"] as? String == "guardian" {
            relation = .guardian
            parent = reviewedID ?? declared
        } else {
            relation = source?["subagent"] != nil ? .subagent : (fork == nil ? .main : .fork)
            parent = nil
        }
        if let history = meta["history_base"] as? Object {
            guard let key = history["thread_id"] as? String, key.isSessionID,
                  let offset = history["end_byte_offset"] as? Int, offset >= 0,
                  let ordinal = history["end_ordinal_exclusive"] as? Int, ordinal >= 0 else {
                throw LibraryError("Codex 历史引用格式异常\n\(url.lastPathComponent)")
            }
            base = Base(fileID: key, endOrdinal: ordinal, endByte: offset)
        } else {
            base = nil
        }
    }
}

struct CodexCatalog {
    var sessions = [Session]()
    var warnings = [String]()
    var files = [String: [Rollout]]()
    var parents = [String: String]()
    var nativePaths = [String: String]()
    var spawnEdges = [String: String]()
    var byFileID = [String: Rollout]()

    init(root: URL, cache: inout [URL: Rollout]) throws {
        let database = root.appending(path: "state_5.sqlite")
        var threads = [String: [String: String]]()
        if try FileStamp.read(database) != nil {
            do {
                let db = try Database(database)
                let query = """
                    SELECT id, rollout_path, COALESCE(NULLIF(name,''), title) AS title,
                           first_user_message, updated_at, model, archived, created_at
                    FROM threads
                    """
                for row in try db.rows(query) {
                    guard let id = row["id"], id.isSessionID else { continue }
                    threads[id] = row
                    nativePaths[id] = row["rollout_path"]
                }
                if try db.hasTable("thread_spawn_edges") {
                    for row in try db.rows("SELECT parent_thread_id, child_thread_id FROM thread_spawn_edges") {
                        if let child = row["child_thread_id"] {
                            spawnEdges[child] = row["parent_thread_id"]
                        }
                    }
                }
            } catch {
                warnings.append(error.localizedDescription)
            }
        }
        var next = [URL: Rollout]()
        for name in ["sessions", "archived_sessions"] {
            let urls = try SessionCore.files(in: root.appending(path: name)) {
                $0.lastPathComponent.hasSuffix(".jsonl") || $0.lastPathComponent.hasSuffix(".jsonl.zst")
            }
            for url in urls {
                do {
                    let stamp = try FileStamp.file(url)
                    let rollout: Rollout
                    if let old = cache[url], old.stamp == stamp {
                        rollout = old
                    } else {
                        rollout = try Rollout(url: url, stamp: stamp, archived: name == "archived_sessions")
                    }
                    next[url] = rollout
                    files[rollout.id, default: []].append(rollout)
                    if let other = byFileID[rollout.fileID], other.id != rollout.id {
                        warnings.append("多个对话使用了同一份历史文件 ID\n\(url.lastPathComponent)")
                    }
                    byFileID[rollout.fileID] = rollout
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    warnings.append(error.localizedDescription)
                }
            }
        }
        cache = next

        for (id, versions) in files {
            let thread = threads[id] ?? [:]
            let current = versions.first(where: { $0.file.path.removingZstd == thread["rollout_path"]?.removingZstd })
            guard let head = current ?? versions.max(by: { $0.stamp.modified < $1.stamp.modified }) else { continue }
            if let parent = head.parent, parent.isSessionID { parents[id] = parent }
            let preview = cleanPrompt(thread["first_user_message"] ?? "").abbreviated()
            let title = cleanPrompt(thread["title"] ?? "").abbreviated()
            var row = Session(
                id: SessionID(.codex, id), title: title, preview: preview, project: head.project,
                updated: thread["updated_at"].flatMap(Double.init).map(Date.init(timeIntervalSince1970:)) ?? head.stamp.date,
                created: head.created ?? thread["created_at"].flatMap(Double.init).map(Date.init(timeIntervalSince1970:)),
                model: thread["model"] ?? "", archived: head.archived || thread["archived"] == "1",
                relation: head.relation, byteCount: versions.reduce(0) { $0 + $1.stamp.size }, file: head.file
            )
            row.revision = versions.map(\.stamp)
            row.parts = [Segment(file: head.file)]
            var cursor = head
            var visited: Set<String> = [head.fileID]
            // end_ordinal_exclusive 以完整历史计数，end_byte_offset 只针对所指的物理文件。
            while let base = cursor.base {
                guard let prior = byFileID[base.fileID], visited.insert(base.fileID).inserted else {
                    row.transcriptWarning = "部分前序历史缺失或引用成环，仅显示可以定位的对话。"
                    break
                }
                let localCount = base.endOrdinal - (prior.base?.endOrdinal ?? 0)
                guard localCount >= 0 else {
                    row.transcriptWarning = "前序历史的记录范围异常。"
                    break
                }
                row.parts.insert(Segment(file: prior.file, endByte: base.endByte, endOrdinal: localCount), at: 0)
                row.revision.append(prior.stamp)
                cursor = prior
            }
            sessions.append(row)
        }
        sessions = organize(sessions, parents: parents)
    }
}

extension String {
    var removingZstd: String {
        #if os(Windows)
        var name = replacingOccurrences(of: "\\", with: "/").lowercased()
        if name.hasPrefix("//?/") { name.removeFirst(4) }
        if name.hasPrefix("/"), name.dropFirst(2).first == ":" { name.removeFirst() }
        #else
        let name = self
        #endif
        return name.hasSuffix(".zst") ? String(name.dropLast(4)) : name
    }
}
