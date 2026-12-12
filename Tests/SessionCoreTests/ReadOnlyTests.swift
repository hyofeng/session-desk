import Foundation
import Testing
@testable import SessionCore

@Test func copilotReadsWorkspaceAndSkipsChildEvents() async throws {
    let env = try TemporaryLibrary()
    let root = env.home.appending(path: ".copilot/session-state/abc")
    try env.write(Data("""
        id: abc
        name: "Project: A"
        summary: |
          A short summary
        cwd: /projects/demo
        created_at: 2026-08-12T10:02:00Z
        """.utf8), to: root.appending(path: "workspace.yaml"))
    let events = try env.write([
        ["type": "session.start", "data": ["sessionId": "abc", "context": ["cwd": "/old"]] as Object],
        ["type": "user.message", "data": ["content": "问题"]],
        ["type": "assistant.message", "data": ["parentToolCallId": "task", "content": "不合并子代理"]],
        ["type": "assistant.message", "data": ["content": "答复", "reasoningText": "不可见"]],
    ], to: root.appending(path: "events.jsonl"))
    let snap = try await env.library.scan()
    let item = try #require(snap.sessions.first)
    #expect(item.client == .copilot && item.title == "Project: A" && item.project == "/projects/demo")
    #expect(item.created != nil && item.preview == "A short summary")
    #expect(item.resumeCommand == "copilot --resume=abc")
    #expect(try Transcript.read(item).messages.map(\.text) == ["问题", "答复"])
    let other = uuid()
    let active = try env.claude(other)
    await #expect(throws: LibraryError.self) { try await env.library.prepare([item.id, SessionID(.claude, other)]) }
    #expect(exists(events) && exists(active))
}

@Test func buddyAndQoderEditionsKeepDistinctIdentities() async throws {
    let env = try TemporaryLibrary()
    for dir in [".workbuddy", ".workbuddy-ai", ".codebuddy"] {
        let base = env.home.appending(path: dir + "/projects/root")
        let rows: [Object] = [
            ["type": "message", "role": "user", "sessionId": "abc", "providerData": ["isMeta": true],
             "content": [["type": "input_text", "text": "注入"]]],
            ["type": "message", "role": "user", "sessionId": "abc", "cwd": "/root",
             "content": [["type": "input_text", "text": "before<user_query>test</user_query>"]]],
            ["type": "function_call_result", "output": ["text": "工具"]],
            ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "reply"]]],
            ["type": "ai-title", "aiTitle": "A title"],
        ]
        try env.write(rows, to: base.appending(path: "abc.jsonl"))
        try env.write(rows, to: base.appending(path: "abc/subagents/agent-01.jsonl"))
    }
    for dir in [".qoder", ".qoder-cn"] {
        let path = env.home.appending(path: dir + "/projects/a/abc.jsonl")
        try env.write([
            ["type": "user", "sessionId": "abc", "cwd": "/demo", "message": ["content": "测试"]],
            ["type": "assistant", "message": ["content": [["type": "text", "text": "已完成"]]]],
        ], to: path)
    }
    let scan = try await env.library.scan()
    #expect(scan.sessions.count == 5)
    #expect(Set(scan.sessions.map(\.id)).count == 5)
    #expect(Set(scan.sessions.map(\.id.storageKey)).count == 5)
    let commands = scan.sessions.filter { $0.client == .qoder }.compactMap(\.resumeCommand)
    #expect(Set(commands) == ["qodercli --resume abc", "qoderclicn --resume abc"])
    for row in scan.sessions {
        #expect(!row.canDelete)
        let transcript = try Transcript.read(row)
        #expect(transcript.messages.count == 2)
        if row.client == .workbuddy {
            #expect(row.preview == "test")
            #expect(row.title == "A title")
        }
        if row.client == .codebuddy { #expect(row.resumeCommand == "codebuddy --resume abc") }
        await #expect(throws: LibraryError.self) { try await env.library.prepare([row.id]) }
        #expect(exists(row.file))
    }
}

@Test func deepSeekLatestCompressedGenerationAndProjection() async throws {
    let env = try TemporaryLibrary()
    let folder = env.home.appending(path: ".dsh/sessions/project/run")
    let data: [Object] = [
        ["type": "session", "id": "d-1", "cwd": "/example", "version": 4],
        ["type": "user/message", "data": ["id": "u", "content": [["type": "text", "text": "Prompt"]]] as Object],
        ["type": "user/message", "data": ["id": "u", "content": "duplicate"]],
        ["type": "assistant/message", "surfaceOp": ["op": "replace"], "data": ["message": ["content": "替换"]]],
        ["type": "assistant/message", "data": ["message": ["id": "answer", "content": [
            ["type": "thinking", "text": "private"], ["type": "text", "text": "Final"],
        ]] as Object]],
    ]
    try env.write([["type": "session", "id": "old"]], to: folder.appending(path: "session.v2.jsonl"))
    let source = try env.write(data, to: folder.appending(path: "session.v10.jsonl"))
    let bin = try #require(["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"].first { FileManager.default.isExecutableFile(atPath: $0) })
    let result = try runCommand(URL(filePath: bin), ["-q", source.path, "-o", source.path + ".zstd"], locations: env.locations)
    try #require(result.status == 0)
    let scan = try await env.library.scan()
    let row = try #require(scan.sessions.first)
    #expect(scan.sessions.count == 1 && row.id.value == "d-1" && row.file.pathExtension == "zstd")
    #expect(try Transcript.read(row).messages.map(\.text) == ["Prompt", "Final"])
    await #expect(throws: LibraryError.self) { try await env.library.prepare([row.id]) }
    let frame = try Data(contentsOf: row.file)
    try (frame + frame.prefix(frame.count / 2)).write(to: row.file)
    let incomplete = try Transcript.read(row)
    #expect(incomplete.messages.map(\.text) == ["Prompt", "Final"])
    #expect(!incomplete.warnings.isEmpty)
}

@Test func antigravityDesktopEmptyWorkspaceAndRepeatedStep() async throws {
    let env = try TemporaryLibrary()
    let account = env.locations.ide
    let id = uuid()
    let database = try env.database(account.appending(path: "conversation_summaries.db"), setup: [
        "CREATE TABLE conversation_summaries (conversation_id TEXT PRIMARY KEY, title TEXT, workspace_uris TEXT)",
    ])
    try database.execute("INSERT INTO conversation_summaries VALUES(?, 'Desktop', '')", [id])
    let path = account.appending(path: "brain/" + id + "/.system_generated/logs/transcript_full.jsonl")
    try env.write([
        ["step_index": 0, "type": "USER_INPUT", "content": "Question"],
        ["step_index": 1, "type": "PLANNER_RESPONSE", "content": "draft"],
        ["step_index": 1, "type": "PLANNER_RESPONSE", "content": "Answer"],
    ], to: path)
    let snapshot = try await env.library.scan()
    let row = try #require(snapshot.sessions.first)
    #expect(snapshot.warnings.isEmpty && row.title == "Desktop" && row.project.isEmpty)
    #expect(!row.canDelete && row.resumeCommand == nil)
    #expect(try Transcript.read(row).messages.map(\.text) == ["Question", "Answer"])
    await #expect(throws: LibraryError.self) { try await env.library.prepare([row.id]) }
    #expect(exists(path))
}
