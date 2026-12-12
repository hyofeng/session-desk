import Foundation
import Testing
@testable import SessionCore

private func one(_ provider: Provider, _ env: TemporaryLibrary) async throws -> Session {
    let scan = try await env.library.scan()
    try #require(scan.warnings.isEmpty)
    let rows = scan.sessions.filter { $0.client == provider }
    try #require(rows.count == 1)
    return try #require(rows.first)
}

@Test func sourceListAndPlatformPaths() throws {
    let env = try TemporaryLibrary()
    #expect(Provider.allCases.count == 19)
    #expect(Set(Provider.allCases.filter { !$0.canDelete }) == [.mcode, .dsh, .copilot, .workbuddy, .codebuddy, .qoder, .zcode])
    let windows = Locations(home: env.home, platform: .windows)
    #expect(windows.desktop == env.home.appending(path: "AppData/Roaming/Claude/claude-code-sessions"))
    #expect(windows.hermes == env.home.appending(path: "AppData/Local/hermes"))
    let configured = Locations(home: env.home, environment: [
        "DSH_HOME": "~/storage/dsh", "PI_PROFILE": "work", "KIMI_CODE_HOME": "~/kimi-data",
        "XDG_DATA_HOME": "~/local-data", "QODERCN_CONFIG_DIR": "~/qoder-local",
    ])
    #expect(try configured.paths(for: .dsh).first?.path == env.home.appending(path: "storage/dsh/sessions").path)
    #expect(try configured.paths(for: .omp).first == env.home.appending(path: ".omp/profiles/work/agent/sessions"))
    #expect(configured.kimi.path.hasSuffix("kimi-data"))
    #expect(configured.openCodeDB == env.home.appending(path: "local-data/opencode/opencode.db"))
    #expect(try configured.paths(for: .qoder).last == env.home.appending(path: "qoder-local/projects"))
    let relative = Locations(home: env.home, environment: ["PI_CODING_AGENT_SESSION_DIR": "../ambiguous"])
    #expect(throws: LibraryError.self) { try relative.paths(for: .pi) }
}

@Test func desktopIsOneConversationAndPreservesExistingIdentity() async throws {
    let env = try TemporaryLibrary()
    let id = uuid()
    let file = try env.claude(id)
    let code = try await one(.claude, env)
    let meta = try env.write([["cliSessionId": id, "title": "Desktop title"]], to: env.locations.desktopRoots[1].appending(path: "b/local_desk.json"))
    let desktop = try await one(.claudeDesktop, env)
    #expect(code.id == desktop.id)
    #expect(desktop.title == "Desktop title")
    #expect(try await env.library.scan().sessions.count == 1)
    let plan = try await env.library.prepare([desktop.id])
    #expect(plan.fileCount == 2)
    try await env.library.execute(plan)
    #expect(!exists(file) && !exists(meta))
}

@Test func piBranchesLegacyAndOmpArtifacts() async throws {
    let env = try TemporaryLibrary()
    let pi = try env.write([
        ["type": "session", "id": "pi.A1", "version": 3, "cwd": "/example"],
        ["type": "message", "id": "base", "message": ["role": "user", "content": "真实问题"]],
        ["type": "message", "id": "a", "parentId": "base", "message": ["role": "assistant", "content": "放弃的分支"]],
        ["type": "session_info", "id": "t", "parentId": "a", "name": "分支实验"],
        ["type": "message", "id": "b", "parentId": "base", "message": ["role": "assistant", "content": "保留的分支"]],
    ], to: env.home.appending(path: ".pi/agent/sessions/project/p.jsonl"))
    let piRow = try await one(.pi, env)
    #expect(piRow.title == "分支实验")
    #expect(try Transcript.read(piRow).messages.map(\.text) == ["真实问题", "保留的分支"])
    let omp = try env.write([
        ["type": "title", "title": "当前标题"],
        ["type": "session", "id": "omp.1", "title": "原始标题", "version": 1],
        ["type": "message", "message": ["role": "user", "content": "旧格式"]],
    ], to: env.home.appending(path: ".omp/agent/sessions/a/o.jsonl"))
    let associated = try env.write(Data(), to: omp.deletingPathExtension().appending(path: "draft.md"))
    let backup = try env.write(Data(), to: omp.appendingPathExtension("2.bak"))
    let unrelated = try env.write(Data(), to: omp.deletingLastPathComponent().appending(path: "keep.2.bak"))
    let ompRow = try await one(.omp, env)
    #expect(ompRow.title == "当前标题" && ompRow.preview == "旧格式")
    let result = try await TranscriptIndex().search("放弃的分支", in: [piRow, ompRow])
    #expect(result.matches.isEmpty)
    let plan = try await env.library.prepare([piRow.id, ompRow.id])
    #expect(plan.fileCount == 4)
    try await env.library.execute(plan)
    #expect(!exists(pi) && !exists(omp) && !exists(associated) && !exists(backup) && exists(unrelated))
}

@Test func geminiReplayAndLegacyMigration() async throws {
    let env = try TemporaryLibrary()
    let base = env.home.appending(path: ".gemini/tmp/a")
    try env.write(Data("/projects/demo\n".utf8), to: base.appending(path: ".project_root"))
    let old = try env.write([["sessionId": "g1", "messages": [["type": "user", "content": "旧问题"]]]],
                            to: base.appending(path: "chats/session-g1.json"))
    let legacy = try await one(.gemini, env)
    #expect(legacy.preview == "旧问题")
    let active = try env.write([
        ["sessionId": "g1", "startTime": "2026-08-08T09:00:00Z"],
        ["$set": ["messages": [["id": "u", "type": "user", "content": [["text": "问句"]]]]]],
        ["id": "m", "type": "gemini", "content": "草稿"],
        ["id": "m", "type": "gemini", "content": "定稿"],
        ["id": "u2", "type": "user", "content": "撤回"],
        ["$rewindTo": "u2"],
    ], to: base.appending(path: "chats/session-g1.jsonl"))
    let item = try await one(.gemini, env)
    #expect(item.project == "/projects/demo")
    #expect(try Transcript.read(item).messages.map(\.text) == ["问句", "定稿"])
    let plan = try await env.library.prepare([item.id])
    try await env.library.execute(plan)
    #expect(!exists(old) && !exists(active))
    #expect(exists(base.appending(path: ".project_root")))
}

@Test func grokArchiveAndOpenClawIndex() async throws {
    let env = try TemporaryLibrary()
    let folder = env.home.appending(path: ".grok/archived_sessions/day/grok-1")
    try env.write([["info": ["id": "grok-1", "cwd": "/work"], "generated_title": "归档测试"]], to: folder.appending(path: "summary.json"))
    try env.write([["type": "reasoning", "content": "私有"], ["type": "user", "content": "hello"]],
                  to: folder.appending(path: "chat_history.jsonl"))
    let grok = try await one(.grokbuild, env)
    #expect(grok.archived && grok.title == "归档测试")
    #expect(try Transcript.read(grok).messages.map(\.text) == ["hello"])
    let open = env.home.appending(path: ".openclaw/agents/team/sessions")
    let file = try env.write([
        ["type": "session", "id": "oc-a", "cwd": "/work"],
        ["type": "message", "message": ["role": "user", "content": "test"]],
    ], to: open.appending(path: "oc-a.jsonl"))
    let cache = try env.write([["main": ["sessionId": "oc-a", "displayName": "名称"], "keep": ["sessionId": "oc-b"]]],
                              to: open.appending(path: "sessions.json"))
    let claw = try await one(.openclaw, env)
    #expect(claw.title == "名称")
    let plan = try await env.library.prepare([grok.id, claw.id])
    try await env.library.execute(plan)
    #expect(!exists(folder) && !exists(file))
    #expect(try Set(jsonObject(Data(contentsOf: cache)).keys) == ["keep"])
}

@Test func kimiCommittedWireAndTombstone() async throws {
    let env = try TemporaryLibrary()
    let dir = env.locations.kimi.appending(path: "sessions/workspace/a-1")
    try env.write([["title": "Kimi", "workDir": "/repo"]], to: dir.appending(path: "session-meta/state.json"))
    try env.write([
        ["type": "context.append_message", "message": ["role": "user", "content": "上下文副本"]],
        ["type": "agent.message.appended", "message": ["message": ["role": "user", "content": [["type": "text", "text": "问题"]]]]],
        ["type": "agent.message.appended", "message": ["message": ["role": "assistant", "content": "撤回"]]],
        ["type": "agent.switched", "branch": "next", "base": ["branch": "main", "line": 2] as Object],
        ["type": "human.agent.message.appended", "message": ["message": ["role": "assistant", "content": "新回答"]]],
    ], to: dir.appending(path: "agents/main/wire.jsonl"))
    let row = try await one(.kimi, env)
    #expect(try Transcript.read(row).messages.map(\.text) == ["问题", "新回答"])
    let plan = try await env.library.prepare([row.id])
    try await env.library.execute(plan)
    #expect(!exists(dir))
    let entry = try jsonObject(Data(contentsOf: env.locations.kimi.appending(path: "session_index.jsonl")))
    #expect(entry["deleted"] as? Bool == true && entry.string("sessionId") == "a-1")
    #expect(try children(of: env.locations.kimi.appending(path: "sessions/.index-dirty")).count == 1)
}

@Test func originalClientOwnsAmbiguousSharedPiDirectory() async throws {
    let env = try TemporaryLibrary()
    let dir = env.home.appending(path: "flat")
    let file = try env.write([
        ["type": "session", "version": 1, "id": "abc"],
        ["type": "message", "message": ["role": "user", "content": "test"]],
    ], to: dir.appending(path: "session.jsonl"))
    let library = SessionLibrary(locations: Locations(home: env.home, environment: ["PI_CODING_AGENT_SESSION_DIR": dir.path]))
    let result = try await library.scan()
    try #require(!result.sessions.isEmpty)
    for row in result.sessions {
        await #expect(throws: LibraryError.self) { try await library.prepare([row.id]) }
    }
    #expect(exists(file))
}

@Test func ancestorSymlinkAndChangedLegacyCopyCannotExpandDeletion() async throws {
    let env = try TemporaryLibrary()
    let link = env.home.appending(path: ".pi")
    let other = env.home.appending(path: "outside")
    let linked = try env.write([["type": "session", "version": 3, "id": "external"]],
                               to: other.appending(path: "agent/sessions/p/entry.jsonl"))
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
    let scan = try await env.library.scan()
    #expect(scan.sessions.isEmpty && !scan.warnings.isEmpty)
    let dir = env.home.appending(path: ".gemini/tmp/p/chats")
    let primary = try env.write([["sessionId": "primary"]], to: dir.appending(path: "one.jsonl"))
    let item = try #require(try await env.library.scan().sessions.first)
    let preview = try await env.library.prepare([item.id])
    let unrelated = try env.write([["sessionId": "unrelated"]], to: dir.appending(path: "one.json"))
    await #expect(throws: LibraryError.self) { try await env.library.execute(preview) }
    #expect([primary, unrelated, linked].allSatisfy(exists))
}
