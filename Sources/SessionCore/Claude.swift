import Foundation

struct ClaudeSummary {
    let stamp: FileStamp
    let checkedTitle: Bool
    var prompt = ""
    var project = ""
    var created: Date?
    var customTitle = ""
    var model = ""

    init(file: URL, stamp: FileStamp, needsTitle: Bool) throws {
        self.stamp = stamp
        checkedTitle = needsTitle
        let id = file.deletingPathExtension().lastPathComponent
        var firstProject = ""
        try readClaudeRecords(file) { row in
            if let cwd = row["cwd"] as? String, !cwd.isEmpty {
                if firstProject.isEmpty { firstProject = cwd }
                if project.isEmpty, row["sessionId"] as? String == id { project = cwd }
            }
            if created == nil { created = parseDate(row["timestamp"]) }
            if model.isEmpty, let message = row["message"] as? Object, let value = message["model"] as? String {
                model = value
            }
            if prompt.isEmpty, let (role, text) = claudeMessage(row), role == .user {
                prompt = text.abbreviated()
            }
            return prompt.isEmpty || (model.isEmpty && row["type"] as? String != "assistant")
        }
        // 回退后的文件可能先带有几百 MB 的旧对话。只解析包含当前 ID 的记录。
        if project.isEmpty {
            try readLines(file, containing: [id]) { line, _ in
                guard let row = try? jsonObject(line), row["sessionId"] as? String == id,
                      let cwd = row["cwd"] as? String, !cwd.isEmpty else { return true }
                project = cwd
                return false
            }
            if project.isEmpty { project = firstProject }
        }
        if needsTitle {
            try readLines(file, containing: ["\"custom-title\""]) { line, _ in
                if let row = try? jsonObject(line), row["type"] as? String == "custom-title",
                   row["sessionId"] as? String == id, let title = row["customTitle"] as? String {
                    customTitle = title.abbreviated()
                }
                return true
            }
        }
        guard try FileStamp.file(file) == stamp else {
            throw LibraryError("Claude 正在更新会话，请刷新\n\(file.lastPathComponent)")
        }
    }
}

struct ClaudeCatalog {
    private struct DesktopKey: Hashable {
        let directory: URL
        let localID: String
    }

    var sessions = [Session]()
    var metadata = [String: [URL]]()
    var transcripts = [String: [URL]]()
    var aliases = [String: String]()
    var parents = [String: String]()
    var warnings = [String]()

    init(locations: Locations, cache: inout [URL: ClaudeSummary]) throws {
        var owners = [String: Set<String>]()
        var localMap = [DesktopKey: String]()
        var branches = [String: DesktopKey]()
        var titles = [String: String]()
        let records = try locations.desktopRoots.flatMap { root in
            try files(in: root) { $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json" }
        }
        for url in records {
            do {
                let before = try FileStamp.file(url)
                let row = try jsonObject(Data(contentsOf: url))
                guard try FileStamp.file(url) == before else {
                    throw LibraryError("Desktop 信息正在变化，请刷新")
                }
                guard let id = row["cliSessionId"] as? String, id.isSessionID else { continue }
                metadata[id, default: []].append(url)
                if let title = row["title"] as? String, !title.trimmed.isEmpty {
                    titles[id] = title.abbreviated()
                }
                let directory = url.deletingLastPathComponent()
                if let local = row["sessionId"] as? String {
                    localMap[DesktopKey(directory: directory, localID: local)] = id
                }
                if let spawn = row["spawnedFrom"] as? Object, spawn["btw"] as? Bool == true,
                   let parent = spawn["sessionId"] as? String {
                    branches[id] = DesktopKey(directory: directory, localID: parent)
                }
                guard let edges = row["rewindEdges"] as? [Object], !edges.isEmpty else { continue }
                var links = [String: Set<String>]()
                for edge in edges {
                    guard let lhs = edge["parent"] as? String, lhs.isSessionID,
                          let rhs = edge["child"] as? String, rhs.isSessionID else { continue }
                    links[lhs, default: []].insert(rhs)
                    links[rhs, default: []].insert(lhs)
                }
                var pending = [id]
                while let next = pending.popLast() {
                    guard owners[next, default: []].insert(id).inserted else { continue }
                    for neighbour in links[next] ?? [] where owners[neighbour]?.contains(id) != true {
                        pending.append(neighbour)
                    }
                }
            } catch {
                warnings.append("Claude Desktop · \(url.lastPathComponent) · \(error.localizedDescription)")
            }
        }
        // 旧 ID 只有唯一归属时才随当前版本合并。
        for (old, candidates) in owners where candidates.count == 1 {
            if let current = candidates.first, old != current { aliases[old] = current }
        }
        for (child, parentKey) in branches {
            guard let resolved = localMap[parentKey] else { continue }
            let parent = aliases[resolved] ?? resolved
            let id = aliases[child] ?? child
            if parent != id { parents[id] = parent }
        }

        let urls = try files(in: locations.claude, depth: 2) {
            $0.pathExtension == "jsonl" && $0.deletingLastPathComponent().deletingLastPathComponent().path == locations.claude.path
        }
        for url in urls {
            let id = url.deletingPathExtension().lastPathComponent
            guard id.isSessionID else { continue }
            transcripts[aliases[id] ?? id, default: []].append(url)
        }

        var next = [URL: ClaudeSummary]()
        for (id, versions) in transcripts {
            guard let file = versions.first(where: { $0.lastPathComponent == id + ".jsonl" }) ?? versions.first else { continue }
            do {
                let stamp = try FileStamp.file(file)
                let summary: ClaudeSummary
                if let cached = cache[file], cached.stamp == stamp, titles[id] != nil || cached.checkedTitle {
                    summary = cached
                } else {
                    summary = try ClaudeSummary(file: file, stamp: stamp, needsTitle: titles[id] == nil)
                }
                next[file] = summary
                let revisions = try versions.map(FileStamp.file)
                let row = Session(
                    id: SessionID(.claude, id), title: titles[id] ?? summary.customTitle, preview: summary.prompt,
                    project: summary.project, updated: stamp.date, created: summary.created, model: summary.model,
                    relation: parents[id] == nil ? .main : .btw,
                    aliases: aliases.compactMap { $1 == id ? $0 : nil }.sorted(),
                    byteCount: revisions.reduce(0) { $0 + $1.size }, file: file,
                    parts: [Segment(file: file)], revision: revisions, desktopLinked: metadata[id] != nil
                )
                sessions.append(row)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                warnings.append(error.localizedDescription)
            }
        }
        cache = next
        sessions = organize(sessions, parents: parents)
    }
}
