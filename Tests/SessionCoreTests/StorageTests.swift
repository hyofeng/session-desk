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
