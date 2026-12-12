import Foundation
import Testing
@testable import SessionCore

@Test func preciseSessionIDs() {
    let id = UUID().uuidString.lowercased()
    #expect(id.isSessionID)
    #expect(!("../" + id).isSessionID)
    #expect(!(id + ".db").isSessionID)
}

@Test func searchRespectsChangesAndCancellation() async throws {
    let env = try TemporaryLibrary()
    let key = uuid()
    let source = try env.claude(key)
    let first = try await env.library.scan()
    let index = TranscriptIndex()
    let firstHit = try await index.search("回答", in: first.sessions)
    #expect(firstHit.finished == 1 && firstHit.matches.count == 1)
    try env.write([
        ["type": "user", "sessionId": key, "cwd": "/different", "message": ["content": "项目详情"]],
        ["type": "user", "message": ["content": [["type": "tool_result", "content": "回答"]]]],
        ["type": "assistant", "message": ["content": [["type": "text", "text": "updated"]]]],
    ], to: source)
    let next = try await env.library.scan()
    #expect(try await index.search("回答", in: next.sessions).matches.isEmpty)
    #expect(try await index.search("UPDATED", in: next.sessions).matches.count == 1)
    let result = Task {
        try await index.search("updated", in: next.sessions) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    await #expect(throws: CancellationError.self) { try await result.value }
    let transcript = try Transcript.read(#require(next.sessions.first))
    let md = transcript.markdown(for: try #require(next.sessions.first), includeProgress: false)
    #expect(md.contains("项目详情") && md.contains("updated") && !md.contains("tool_result"))
}

@Test func selectingMultipleSourcesRechecksEveryProviderFirst() async throws {
    let env = try TemporaryLibrary()
    let key = uuid(), other = uuid()
    let claude = try env.claude(key)
    let agy = try env.write(Data(), to: env.locations.agy.appending(path: "conversations/" + other + ".db"))
    let ids: Set<SessionID> = [SessionID(.claude, key), SessionID(.agy, other)]
    let preview = try await env.library.prepare(ids)
    try env.write(Data("change".utf8), to: agy)
    await #expect(throws: LibraryError.self) { try await env.library.execute(preview) }
    #expect(exists(claude) && exists(agy))
    let confirmed = try await env.library.prepare(ids)
    try await env.library.execute(confirmed)
    #expect(!exists(claude) && !exists(agy))
    await #expect(throws: LibraryError.self) { try await env.library.execute(confirmed) }
}

@Test func longClaudeRecordsAndEmbeddedLineBreaks() async throws {
    let env = try TemporaryLibrary()
    let id = uuid()
    let longString = String(repeating: "a", count: 165_000)
    let data = """
    {"type":"user","sessionId":"\(id)","cwd":"/A","message":{"content":"第一行
    第二行"}}
    {"type":"assistant","message":{"content":[{"type":"text","text":"\(longString)"}]}}
    """
    try env.write(Data(data.utf8), to: env.locations.claude.appending(path: "sample/\(id).jsonl"))
    let snapshot = try await env.library.scan()
    let session = try #require(snapshot.sessions.first)
    let transcript = try Transcript.read(session)
    #expect(transcript.messages.map(\.text) == ["第一行\u{2028}第二行", longString])
}

@Test func sharedStreamPreservesLongLinesAcrossBufferBoundaries() throws {
    let env = try TemporaryLibrary()
    let lines = [
        Data((String(repeating: "x", count: 65535) + "\n").utf8),
        Data("\r\n".utf8),
        Data((String(repeating: "会话", count: 55000) + "\r\n").utf8),
        Data(String(repeating: "未换行", count: 20000).utf8)
    ]
    // Windows 版 zstd CLI 可能只支持当前代码页。先生成样本，再让实际读取器打开中文路径。
    let samples = env.home.appending(path: "samples")
    try env.write(lines.reduce(Data(), +), to: samples.appending(path: "event-log.jsonl"))
    let bin = try #require(installedTool("zstd"))
    let result = try runCommand(bin, ["-q", "samples/event-log.jsonl"], locations: env.locations)
    try #require(result.status == 0, "zstd: \(result.output)")
    let dir = env.home.appending(path: "含空格的目录 A")
    try FileManager.default.moveItem(at: samples, to: dir)
    let input = dir.appending(path: "event-log.jsonl")
    for url in [input, input.appendingPathExtension("zst")] {
        var received = [Data]()
        try readLines(url) { data, number in
            guard number <= lines.count else { throw LibraryError("读到了重复的末行") }
            received.append(data)
            return true
        }
        #expect(received.count == lines.count)
        for (actual, expected) in zip(received, lines) { #expect(actual == expected) }
        var numbers = [Int]()
        try readLines(url, containing: ["未换行"]) { _, number in
            numbers.append(number)
            return true
        }
        #expect(numbers == [4])
    }
}

@Test func componentBoundaryRejectsSiblingWithSameNamePrefix() throws {
    let env = try TemporaryLibrary()
    let parent = env.home.appending(path: "workspace")
    let item = env.home.appending(path: "workspace-copy/session.jsonl")
    #expect(!item.isInside(parent))
    #expect(throws: LibraryError.self) { try checkPath(item, under: parent) }
    #expect(!parent.isInside(parent))
}

#if os(Windows)
@Test func windowsPathsAndResumeCommands() async throws {
    let env = try TemporaryLibrary()
    let path = env.home.appending(path: ".pi/agent/sessions/project 'Q'/session.jsonl")
    try env.write([
        ["type": "session", "version": 1, "id": "test-1", "cwd": #"C:\项目\demo"#],
        ["type": "message", "message": ["role": "user", "content": "界面"]],
    ], to: path)
    let snapshot = try await env.library.scan()
    let session = try #require(snapshot.sessions.first)
    #expect(session.resumeCommand?.contains("project ''Q''") == true)
    #expect(session.projectName == "demo")
    #expect(!validComponent("text:alternate"))
    #expect(!validComponent("a."))
    #expect(try FileStamp.file(path).regular)
    #expect(env.locations.desktop.diskPath.hasSuffix(#"AppData\Roaming\Claude\claude-code-sessions"#))
}
#endif
