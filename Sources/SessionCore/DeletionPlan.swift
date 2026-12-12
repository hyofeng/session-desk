import Foundation

public struct Removal: Identifiable, Equatable, Sendable {
    public let id: SessionID
    public let title: String
    public let project: String
    public let relation: Relation
    public let files: [URL]
    public let database: URL?

    init(_ id: SessionID, session: Session?, relation: Relation, files: [URL]) {
        self.id = id
        self.title = session?.displayTitle ?? relation.rawValue
        self.project = session?.project ?? ""
        self.relation = session?.relation ?? relation
        self.files = files.sorted { $0.path < $1.path }
        database = session?.isDatabase == true ? session?.file : nil
    }
}

struct NativeBatch: Equatable, Sendable {
    let root: String
    let members: Set<String>
}

public struct DeletionPlan: Equatable, Sendable {
    public let selection: Set<SessionID>
    public internal(set) var items = [Removal]()
    public internal(set) var preserved = [String]()
    public internal(set) var retainedFiles = [URL]()
    public internal(set) var blockers = [String]()
    public var totalBytes: Int64 { stamps.values.filter(\.regular).reduce(0) { $0 + $1.size } }
    public var fileCount: Int { stamps.values.filter(\.regular).count }
    public var providers: [Provider] { Provider.allCases.filter { provider in selection.contains { $0.provider == provider } } }

    var batches = [NativeBatch]()
    var claudeTranscripts = [URL]()
    var claudeMetadata = [URL]()
    var agyIDs = Set<String>()
    var mirrorIDs = Set<String>()
    var stamps = [URL: FileStamp]()
    var shared = [URL: FileStamp]()
    var idle = Set<URL>()
    var executable: URL?
    var stores = [SessionID: SessionStore]()

    mutating func include(_ url: URL, under root: URL) throws {
        try checkPath(url, under: root)
        guard let stamp = try FileStamp.read(url) else { throw LibraryError("会话文件已变化，请刷新") }
        stamps[url] = stamp
        if stamp.directory {
            for item in try children(of: url) {
                try include(item, under: root)
            }
        } else if stamp.regular {
            idle.insert(url)
        } else {
            throw LibraryError("删除范围中发现非常规文件\n\(url.path)")
        }
    }

    mutating func addCodex(_ catalog: CodexCatalog, ids: Set<String>, locations: Locations) throws {
        let root = locations.codex
        let sessions = Dictionary(uniqueKeysWithValues: catalog.sessions.map { ($0.id.value, $0) })
        guard ids.isSubset(of: sessions.keys) else { throw LibraryError("Codex 对话已变化，请先刷新") }
        blockers += catalog.warnings
        let affected = descendants(ids, parents: catalog.parents)
        var owners = [String: String]()
        var members = [String: Set<String>]()
        var prerequisites = [String: Set<String>]()
        for id in affected.sorted() {
            guard let session = sessions[id], let paths = catalog.files[id] else {
                throw LibraryError("关联对话已变化，请刷新")
            }
            guard id.isSessionID else { throw LibraryError("会话 ID 格式异常") }
            if catalog.nativePaths[id]?.removingZstd != session.file.path.removingZstd {
                blockers.append("Codex 原生目录与实际文件不一致，无法安全删除 \(id)")
            }
            for path in paths { try include(path.file, under: root) }
            items.append(Removal(session.id, session: session, relation: session.relation, files: paths.map(\.file)))

            // CLI 自动级联 thread_spawn。侧边、审批和显式选择的独立分叉需分别调用 CLI。
            var owner = id
            var seen = Set<String>()
            while sessions[owner]?.relation == .child, let parent = catalog.parents[owner], affected.contains(parent) {
                guard seen.insert(owner).inserted else { throw LibraryError("Codex 子代理关系存在循环") }
                guard catalog.spawnEdges[owner] == parent else {
                    throw LibraryError("Codex 子代理关系与原生索引不一致，无法确认级联范围")
                }
                owner = parent
            }
            owners[id] = owner
            members[owner, default: []].insert(id)
        }
        for (child, parent) in catalog.spawnEdges where affected.contains(parent) {
            if !affected.contains(child) || owners[child] != owners[parent] {
                blockers.append("原生索引包含未确认的子代理 \(child)，已阻止删除。")
            }
        }
        for session in catalog.sessions where session.relation == .side {
            let id = session.id.value
            if let parent = catalog.parents[id], let group = owners[parent], affected.contains(id) {
                prerequisites[group, default: []].insert(id)
            }
        }
        for file in catalog.byFileID.values {
            if file.relation == .fork, let fork = file.fork, affected.contains(fork), !affected.contains(file.id) {
                preserved.append(file.id)
            }
            guard let history = file.base, let source = catalog.byFileID[history.fileID],
                  let base = owners[source.id], history.fileID != file.fileID else { continue }
            if let group = owners[file.id] {
                if group != base { prerequisites[base, default: []].insert(group) }
            } else {
                blockers.append("未选中的对话 \(file.id) 仍引用这段历史，不能删除。")
            }
        }
        func rank(_ id: String) -> Int {
            switch sessions[id]?.relation {
            case .side: 0
            case .guardian: 2
            default: 1
            }
        }
        var scheduled = Set<String>()
        let order = members.keys.sorted { (rank($0), $0) < (rank($1), $1) }
        while scheduled.count < order.count {
            guard let next = order.first(where: {
                !scheduled.contains($0) && (prerequisites[$0] ?? []).isSubset(of: scheduled)
            }) else { throw LibraryError("Codex 会话之间存在循环依赖，无法确定清理顺序") }
            scheduled.insert(next)
            batches.append(NativeBatch(root: next, members: members[next] ?? []))
        }
        if let cli = codexExecutable() {
            let help = try runCommand(cli, ["delete", "--help"], locations: locations)
            if help.status == 0, help.output.contains("--force") { executable = cli }
        }
        if executable == nil { blockers.append("找不到支持 delete --force 的 Codex CLI，请检查本机安装。") }
        for name in ["sqlite/codex.db", "sqlite/codex-dev.db", "history.jsonl",
                     "log/codex-tui.log", "logs_2.sqlite", "state_5.sqlite"] {
            try checkPath(root.appending(path: name), under: root)
        }
    }

    mutating func addClaude(_ catalog: ClaudeCatalog, ids: Set<String>, locations: Locations) throws {
        let sessions = Dictionary(uniqueKeysWithValues: catalog.sessions.map { ($0.id.value, $0) })
        guard ids.isSubset(of: sessions.keys) else { throw LibraryError("Claude 对话已变化，请先刷新") }
        blockers += catalog.warnings
        let groups = descendants(ids, parents: catalog.parents)
        let old = Set(catalog.aliases.compactMap { groups.contains($1) ? $0 : nil })
        for id in groups.union(old).sorted() {
            let group = catalog.aliases[id] ?? id
            let paths = (catalog.transcripts[group] ?? []).filter { $0.lastPathComponent == id + ".jsonl" }
            let metadata = catalog.metadata[id] ?? []
            var all = paths + metadata
            for file in paths {
                try include(file, under: locations.claude)
                let associated = file.deletingPathExtension()
                if let info = try FileStamp.read(associated) {
                    guard info.directory else { throw LibraryError("Claude 附属路径不是普通目录\n\(associated.path)") }
                    try include(associated, under: locations.claude)
                    all.append(associated)
                }
            }
            for file in metadata { try include(file, under: locations.home) }
            claudeMetadata += metadata
            claudeTranscripts += paths
            items.append(Removal(SessionID(.claude, id), session: sessions[id],
                                 relation: old.contains(id) ? .rewind : .btw, files: all))
        }
    }

    mutating func addAgy(_ catalog: AgyCatalog, ids: Set<String>, locations: Locations) throws {
        let sessions = Dictionary(uniqueKeysWithValues: catalog.sessions.map { ($0.id.value, $0) })
        guard ids.isSubset(of: sessions.keys) else { throw LibraryError("Antigravity 对话已变化，请先刷新") }
        agyIDs = descendants(ids, parents: catalog.parents)
        for id in agyIDs.sorted() {
            guard id.isSessionID else { throw LibraryError("Antigravity 对话 ID 异常") }
            let names = [".db", ".db-wal", ".db-shm", ".pb"].map { "conversations/" + id + $0 }
                + ["brain/" + id, "annotations/" + id + ".pbtxt", "presence/" + id + ".lock"]
            let paths = try names.map { locations.agy.appending(path: $0) }.filter { try FileStamp.read($0) != nil }
            for url in paths {
                if url.lastPathComponent != id { _ = try FileStamp.file(url) }
                try include(url, under: locations.home)
            }
            // IDE 有实际同名会话时，连同它的摘要和索引全部保留。
            if try !names.contains(where: { try FileStamp.read(locations.ide.appending(path: $0)) != nil }) {
                mirrorIDs.insert(id)
            }
            items.append(Removal(SessionID(.agy, id), session: sessions[id], relation: .child, files: paths))
        }
        for (base, targets) in [(locations.agy, agyIDs), (locations.ide, mirrorIDs)] where !targets.isEmpty {
            for name in ["cache/last_conversations.json", "history.jsonl", "conversation_summaries.db",
                         "conversation_summaries.db-wal", "jetbox_summaries_proto.pb"] {
                let url = base.appending(path: name)
                try checkPath(url, under: locations.home)
                if try FileStamp.read(url) != nil {
                    shared[url] = try FileStamp.file(url)
                    idle.insert(url)
                }
            }
        }
        _ = try agyChanges(locations)
    }
}

extension SessionLibrary {
    public func prepare(_ choice: Set<SessionID>) throws -> DeletionPlan {
        guard !choice.isEmpty else {
            throw LibraryError("请选择有效的本地对话")
        }
        for id in choice {
            guard id.provider.canDelete else {
                throw LibraryError("\(id.provider.name) 的历史与原应用状态有关联。请在原应用内删除，未执行批量操作。")
            }
            if [.claude, .codex, .agy].contains(id.provider) {
                guard !id.hasSource, id.value.isSessionID else { throw LibraryError("仅原生本地会话可以在此清理") }
            }
        }
        var plan = DeletionPlan(selection: choice)
        for provider in plan.providers {
            let ids = Set(choice.filter { $0.provider == provider }.map(\.value))
            switch provider {
            case .codex:
                let catalog = try CodexCatalog(root: locations.codex, cache: &codexCache)
                try plan.addCodex(catalog, ids: ids, locations: locations)
            case .claude:
                let catalog = try ClaudeCatalog(locations: locations, cache: &claudeCache)
                try plan.addClaude(catalog, ids: ids, locations: locations)
            case .agy:
                try plan.addAgy(AgyCatalog(root: locations.agy), ids: ids, locations: locations)
            case .claudeDesktop:
                throw LibraryError("请通过桌面对话对应的本地记录删除")
            default:
                let selected = choice.filter { $0.provider == provider }
                if provider == .pi || provider == .omp,
                   try locations.piRoot(.pi).url.path == locations.piRoot(.omp).url.path {
                    throw LibraryError("Pi 和 Oh My Pi 使用同一目录，无法区分附属文件。请在原客户端删除。")
                }
                let catalog = try additionalSessions(provider)
                try plan.addStores(catalog, ids: selected)
            }
        }
        plan.preserved = Set(plan.preserved).sorted()
        plan.blockers += try writeLocks(on: plan.idle, locations: locations)
        plan.blockers = Set(plan.blockers).sorted()
        return plan
    }
}
