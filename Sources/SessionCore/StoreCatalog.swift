import Foundation

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? {
        guard let value = (self[key] as? String)?.trimmed, !value.isEmpty else { return nil }
        return value
    }

    func object(_ key: String) -> Object { self[key] as? Object ?? [:] }
}

func userFacingText(_ content: Any?) -> String {
    if let text = content as? String { return text.trimmed }
    if let items = content as? [Any] {
        return items.map(userFacingText).filter { !$0.isEmpty }.joined(separator: "\n")
    }
    guard let part = content as? Object else { return "" }
    if let type = part.string("type"), !["text", "input_text", "output_text"].contains(type) { return "" }
    return part.string("text") ?? ""
}

func eachRecord(_ url: URL, _ visit: (Object) throws -> Void) throws {
    try readLines(url) { bytes, line in
        if bytes.allSatisfy({ $0 == 10 || $0 == 13 || $0 == 32 || $0 == 9 }) { return true }
        guard let row = try? jsonObject(bytes) else {
            throw LibraryError("第 \(line) 行不是完整的 JSON 记录")
        }
        try visit(row)
        return true
    }
}

func directories(_ base: URL) throws -> [URL] {
    guard let stamp = try FileStamp.read(base) else { return [] }
    guard stamp.directory else { throw LibraryError("目录不是普通目录\n\(base.path)") }
    return try children(of: base).filter { try FileStamp.read($0)?.directory == true }.sorted { $0.path < $1.path }
}

func validComponent(_ id: String) -> Bool {
    #if os(Windows)
    if id.contains(":") || id.hasSuffix(".") || id.hasSuffix(" ") { return false }
    #endif
    return !id.isEmpty && id != "." && id != ".." && !id.contains("/") && !id.contains("\\") &&
        !id.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
}

struct Conversation {
    var id = ""
    var title = ""
    var preview = ""
    var project = ""
    var model = ""
    var created: Date?
    var updated: Date?
    var transcript = Transcript()

    mutating func observe(_ timestamp: Any?) {
        guard let date = parseDate(timestamp) else { return }
        created = min(created ?? date, date)
        updated = max(updated ?? date, date)
    }

    mutating func add(_ role: String?, _ content: Any?, at timestamp: Any?, model: String? = nil) {
        guard role == "user" || role == "assistant" else { return }
        let text = userFacingText(content)
        guard !text.isEmpty else { return }
        if let model, !model.isEmpty { self.model = model }
        observe(timestamp)
        let author: Message.Role = role == "user" ? .user : .assistant
        if author == .user, preview.isEmpty { preview = text.abbreviated() }
        transcript.messages.append(Message(id: transcript.messages.count, role: author, text: text, time: parseDate(timestamp)))
    }

    func session(_ store: SessionStore, revision: [FileStamp]) throws -> Session {
        guard !id.isEmpty, !id.contains("\0"), let file = revision.first else {
            throw LibraryError("会话缺少有效 ID")
        }
        return Session(
            id: SessionID(store.provider, id, source: store.file),
            title: title.abbreviated(), preview: preview.abbreviated(), project: project,
            updated: updated ?? created ?? file.date, created: created, model: model, archived: store.archived,
            byteCount: store.kind == .database ? 0 : file.size, file: store.file, revision: revision, store: store
        )
    }
}

extension SessionStore {
    func fingerprint() throws -> [FileStamp] {
        var result = [FileStamp]()
        for url in [file] + dependencies {
            try checkPath(url, under: root)
            result.append(try FileStamp.file(url))
        }
        return result
    }

    func read(_ id: String) throws -> Transcript {
        _ = try fingerprint()
        if kind == .database { return try databaseTranscript(id) }
        guard let parsed = try parseFile(), parsed.id == id else {
            throw LibraryError("会话身份已变化，请刷新")
        }
        return parsed.transcript
    }

    func parseFile() throws -> Conversation? {
        switch provider {
        case .pi, .omp, .openclaw: try readPi()
        case .kimi: try readKimi()
        case .dsh: try readDeepSeek()
        case .codebuddy, .workbuddy: try readBuddy()
        case .qoder: try readQoder()
        case .copilot: try readCopilot()
        case .gemini: try readGemini()
        case .grokbuild: try readGrok()
        case .hermes: try readHermesFile()
        case .opencode: try readOpenCodeFiles()
        case .agy: try readAntigravity()
        default: throw LibraryError("该来源不是独立会话文件")
        }
    }
}

struct StoreCatalog {
    var sessions = [Session]()
    var legacyCopies = [String: [URL]]()
    var warnings = [String]()

    init(provider: Provider, locations: Locations, cache: inout [SessionStore: Session]) throws {
        let stores = try locations.stores(for: provider)
        var next = [SessionStore: Session]()
        var processed = Set<URL>()
        for store in stores where processed.insert(store.file).inserted {
            try Task.checkCancellation()
            do {
                let before = try store.fingerprint()
                if store.kind == .database {
                    sessions += try store.databaseSessions(revision: before)
                } else if let cached = cache[store], cached.revision == before {
                    next[store] = cached
                    sessions.append(cached)
                } else if let parsed = try store.parseFile() {
                    guard try store.fingerprint() == before else { throw LibraryError("会话正在写入，请稍后刷新") }
                    let session = try parsed.session(store, revision: before)
                    sessions.append(session)
                    next[store] = session
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                warnings.append("\(provider.name) · \(store.file.lastPathComponent) · \(error.localizedDescription)")
            }
        }
        if provider == .hermes || provider == .opencode {
            let migrated = Set(sessions.filter(\.isDatabase).map(\.id.value))
            for item in sessions where !item.isDatabase && migrated.contains(item.id.value) {
                legacyCopies[item.id.value, default: []].append(item.file)
            }
            sessions.removeAll { !$0.isDatabase && migrated.contains($0.id.value) }
        }
        cache = next
    }
}

extension Locations {
    func stores(for provider: Provider) throws -> [SessionStore] {
        var result = [SessionStore]()
        let roots = try paths(for: provider)
        func add(_ file: URL, under root: URL, kind: SessionStore.Kind = .transcript,
                 edition: String = "", archived: Bool = false, other: [URL] = []) throws {
            guard try FileStamp.read(file) != nil else { return }
            let dependencies = try other.filter { try FileStamp.read($0) != nil }
            result.append(SessionStore(provider: provider, root: root, file: file, kind: kind,
                                       edition: edition, archived: archived, dependencies: dependencies))
        }
        func db(_ path: URL, root: URL) throws {
            try add(path, under: root, kind: .database, other: [URL(filePath: path.diskPath + "-wal")])
        }
        func jsonLines(_ root: URL) throws -> [URL] {
            try files(in: root, depth: 1) { $0.pathExtension == "jsonl" }
        }

        switch provider {
        case .codebuddy, .workbuddy, .qoder:
            for (base, edition) in buddyRoots(provider) {
                let projects = base.appending(path: "projects")
                for project in try directories(projects) {
                    for url in try jsonLines(project) { try add(url, under: base, edition: edition) }
                }
            }
        case .copilot:
            for folder in try directories(roots[0]) {
                try add(folder.appending(path: "events.jsonl"), under: roots[0], other: [folder.appending(path: "workspace.yaml")])
            }
        case .dsh:
            for project in try directories(roots[0]) {
                for session in try directories(project) {
                    let generations = try files(in: session, depth: 1, matching: { $0.lastPathComponent.hasPrefix("session.v") })
                        .compactMap { path -> (Int, URL)? in
                            guard let match = path.lastPathComponent.wholeMatch(of: /session\.v([0-9]+)\.jsonl(?:\.zstd)?/),
                                  let number = Int(match.1) else { return nil }
                            return (number, path)
                        }
                    if let latest = generations.max(by: { ($0.0, $0.1.path) < ($1.0, $1.1.path) }) {
                        try add(latest.1, under: roots[0])
                    }
                }
            }
        case .gemini:
            for project in try directories(roots[0]) {
                let chats = project.appending(path: "chats")
                for file in try files(in: chats, depth: 1, matching: { ["jsonl", "json"].contains($0.pathExtension) }) {
                    let base = file.deletingPathExtension()
                    if file.pathExtension == "json", try FileStamp.read(base.appendingPathExtension("jsonl")) != nil { continue }
                    try add(file, under: roots[0], other: [project.appending(path: ".project_root")])
                }
            }
        case .grokbuild:
            for root in roots {
                for file in try files(in: root, matching: { $0.lastPathComponent == "summary.json" }) {
                    try add(file, under: root, archived: root.lastPathComponent == "archived_sessions",
                            other: [file.deletingLastPathComponent().appending(path: "chat_history.jsonl")])
                }
            }
        case .pi, .omp:
            let layout = try piRoot(provider)
            for dir in layout.flat ? [layout.url] : try directories(layout.url) {
                for url in try jsonLines(dir) { try add(url, under: layout.url) }
            }
        case .openclaw:
            for agent in try directories(roots[0]) {
                let dir = agent.appending(path: "sessions")
                for url in try jsonLines(dir) {
                    try add(url, under: roots[0], edition: agent.lastPathComponent,
                            other: [dir.appending(path: "sessions.json")])
                }
            }
        case .kimi:
            for workspace in try directories(roots[0]) {
                for folder in try directories(workspace) {
                    let state = [folder.appending(path: "state.json"), folder.appending(path: "session-meta/state.json")]
                    if let meta = try state.first(where: { try FileStamp.read($0) != nil }) {
                        try add(folder.appending(path: "agents/main/wire.jsonl"), under: kimi, other: [meta])
                    }
                }
            }
        case .mcode: try db(roots[0], root: mcode)
        case .zcode: try db(roots[0], root: roots[0].deletingLastPathComponent())
        case .hermes:
            try db(roots[0], root: hermes)
            for file in try files(in: roots[1], depth: 1, matching: { ["jsonl", "json"].contains($0.pathExtension) }) {
                try add(file, under: hermes)
            }
        case .opencode:
            try db(roots[0], root: roots[0].deletingLastPathComponent())
            result += try openCodeFileStores(storage: roots[1])
        case .agy:
            for (base, label) in try antigravityTranscripts() {
                for folder in try directories(base.appending(path: "brain")) {
                    let id = folder.lastPathComponent
                    if base.path == agy.path, id.isSessionID,
                       try FileStamp.read(base.appending(path: "conversations/" + id + ".db"))?.regular == true { continue }
                    let logs = folder.appending(path: ".system_generated/logs")
                    let full = logs.appending(path: "transcript_full.jsonl")
                    let file = try FileStamp.read(full) == nil ? logs.appending(path: "transcript.jsonl") : full
                    try add(file, under: base, kind: .antigravityTranscript, edition: label,
                            other: [base.appending(path: "conversation_summaries.db"), base.appending(path: "conversation_summaries.db-wal")])
                }
            }
        case .codex, .claude, .claudeDesktop: break
        }
        return result
    }
}
