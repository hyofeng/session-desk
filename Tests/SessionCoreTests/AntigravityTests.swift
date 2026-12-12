import Foundation
import Testing
@testable import SessionCore

private func cacheEntry(_ id: String) -> Data {
    // 客户端原生 map 编码。字段 1 是对话 ID，字段 2 是长度为 0 的摘要。
    Data([0x0a, 40, 0x0a, 36]) + Data(id.utf8) + Data([0x12, 0])
}

private func writeAgy(_ env: TemporaryLibrary, _ root: URL, _ ids: [(String, String)]) throws {
    let database = try env.database(root.appending(path: "conversation_summaries.db"), setup: [
        """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY, parent_conversation_id TEXT, title TEXT, preview TEXT,
            workspace_uris TEXT, last_modified_time TEXT
        )
        """,
    ])
    for (id, parent) in ids {
        try database.execute("""
            INSERT INTO conversation_summaries VALUES (?, ?, '原生摘要', '预览', ?, '2026-07-01 14:23:46.123+00:00')
            """, [id, parent, parent.isEmpty ? #"["file:///Users/test/My%20Project"]"# : "[]"])
    }
    let keys = ids.map(\.0)
    let history = keys.map { ["conversationId": $0, "timestamp": 1782925568000, "display": "历史"] as Object }
    try env.write(history, to: root.appending(path: "history.jsonl"))
    try env.write([Dictionary(uniqueKeysWithValues: keys.enumerated().map { ("key\($0.offset)", $0.element) })],
                  to: root.appending(path: "cache/last_conversations.json"))
    try env.write(keys.map(cacheEntry).reduce(Data(), +), to: root.appending(path: "jetbox_summaries_proto.pb"))
}

@Test func agyCascadeCleansOnlyMatchingMirrors() async throws {
    let env = try TemporaryLibrary()
    let cli = env.locations.agy, ide = env.locations.ide
    let main = uuid(), child = uuid(), keep = uuid()
    let keys = [(main, ""), (child, main), (keep, "")]
    try writeAgy(env, cli, keys)
    try writeAgy(env, ide, keys)
    let root = try env.write(Data(), to: cli.appending(path: "conversations/" + main + ".db"))
    let nested = try env.write(Data(), to: cli.appending(path: "conversations/" + child + ".db"))
    let other = try env.write(Data(), to: cli.appending(path: "conversations/" + keep + ".db"))
    let untouched = try env.write(Data("IDE".utf8), to: ide.appending(path: "conversations/" + child + ".pb"))
    let transcript = try env.write([
        ["type": "USER_INPUT", "content": "<USER_REQUEST>实际提问</USER_REQUEST><env>隐藏</env>"],
        ["type": "PLANNER_RESPONSE", "thinking": "隐藏", "content": "最终回答"],
    ], to: cli.appending(path: "brain/" + main + "/.system_generated/logs/transcript.jsonl"))
    let snapshot = try await env.library.scan()
    let row = try #require(snapshot.sessions.first { $0.id.value == main })
    let sub = try #require(snapshot.sessions.first { $0.id.value == child })
    #expect(row.relatedCount == 1 && sub.isNested)
    #expect(sub.project == "/Users/test/My Project")
    #expect(try Transcript.read(row).messages.map(\.text) == ["实际提问", "最终回答"])
    let plan = try await env.library.prepare([row.id])
    #expect(plan.items.count == 2)
    try await env.library.execute(plan)
    #expect(!exists(root) && !exists(nested) && !exists(transcript))
    #expect(exists(other) && exists(untouched))
    for (base, ids) in [(cli, [keep]), (ide, [child, keep])] {
        let db = try Database(base.appending(path: "conversation_summaries.db"))
        let preserved = try db.rows("SELECT conversation_id FROM conversation_summaries").compactMap { $0["conversation_id"] }
        #expect(Set(preserved) == Set(ids))
        let bytes = try Data(contentsOf: base.appending(path: "jetbox_summaries_proto.pb"))
        #expect(bytes == ids.map(cacheEntry).reduce(Data(), +))
        let history = try Data(contentsOf: base.appending(path: "history.jsonl"))
        let historyIDs = try history.split(separator: 10).compactMap { try jsonObject($0)["conversationId"] as? String }
        #expect(historyIDs == ids)
        let cache = try jsonObject(Data(contentsOf: base.appending(path: "cache/last_conversations.json")))
        #expect(Set(cache.values.compactMap { $0 as? String }) == Set(ids))
        #expect(try files(in: base) { $0.lastPathComponent.hasPrefix(".session-desk-") }.isEmpty)
    }
}

@Test func agyInvalidBinaryOrWriteLockStopsBeforeRemoval() async throws {
    let env = try TemporaryLibrary()
    let cli = env.locations.agy, id = uuid()
    try writeAgy(env, cli, [(id, "")])
    let file = try env.write(Data(), to: cli.appending(path: "conversations/" + id + ".db"))
    let key = SessionID(.agy, id)
    let lock = try FileHandle(forWritingTo: file)
    let blocked = try await env.library.prepare([key])
    #expect(!blocked.blockers.isEmpty)
    try lock.close()
    await #expect(throws: LibraryError.self) { try await env.library.execute(blocked) }
    try env.write(Data([0x0a, 0x80]), to: cli.appending(path: "jetbox_summaries_proto.pb"))
    await #expect(throws: LibraryError.self) { try await env.library.prepare([key]) }
    #expect(exists(file))
    let db = try Database(cli.appending(path: "conversation_summaries.db"))
    #expect(try db.rows("SELECT conversation_id FROM conversation_summaries").count == 1)
}
