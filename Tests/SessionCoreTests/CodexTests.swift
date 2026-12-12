import Foundation
import Testing
@testable import SessionCore

@Test func codexNativeTreeAndLocalCatalog() async throws {
    let env = try TemporaryLibrary()
    let state = try env.initializeCodex()
    let main = uuid(), agent = uuid(), side = uuid(), guardian = uuid(), fork = uuid()
    let root = try env.codex(main, db: state)
    let child = try env.codex(agent, db: state, extra: [
        "source": ["subagent": ["thread_spawn": ["parent_thread_id": main, "depth": 1] as Object]],
    ])
    try state.execute("INSERT INTO thread_spawn_edges(parent_thread_id,child_thread_id,status) VALUES(?,?,'closed')", [main, agent])
    let attached = try env.codex(side, db: state, extra: ["attached_thread": true, "forked_from_id": agent],
                                 archived: true, compressed: true)
    let approval = try env.codex(guardian, db: state, extra: [
        "source": ["subagent": ["other": "guardian"]], "parent_thread_id": main,
    ])
    let retained = try env.codex(fork, db: state, extra: ["forked_from_id": main])
    let db = try env.database(env.locations.codex.appending(path: "sqlite/codex-dev.db"), setup: [
        "CREATE TABLE local_thread_catalog (host_id TEXT,thread_id TEXT)",
        "CREATE TABLE local_thread_catalog_metadata (id INTEGER, catalog_revision INTEGER)",
        "INSERT INTO local_thread_catalog_metadata VALUES(1,50)",
    ])
    for id in [main, agent, side, guardian, fork] {
        try db.execute("INSERT INTO local_thread_catalog VALUES('local',?)", [id])
    }
    try db.execute("INSERT INTO local_thread_catalog VALUES('remote',?)", [main])
    let phrase = "The following is the Codex agent history whose request action you are assessing"
    let log = try env.write(Data("\(phrase) \(agent)\n普通记录 \(main)\n\(phrase) \(fork)\n".utf8),
                            to: env.locations.codex.appending(path: "log/codex-tui.log"))
    let snapshot = try await env.library.scan()
    #expect(snapshot.warnings.isEmpty)
    #expect(snapshot.sessions.count == 5)
    #expect(snapshot.sessions.filter { !$0.isNested }.count == 2)
    let row = try #require(snapshot.sessions.first { $0.id.value == side })
    #expect(row.archived && row.relation == .side)
    #expect(try Transcript.read(row).messages.map(\.text) == ["第一条提问", "这里是回答"])
    let plan = try await env.library.prepare([SessionID(.codex, main)])
    #expect(plan.blockers.isEmpty)
    #expect(plan.preserved == [fork])
    #expect(plan.batches.map(\.root) == [side, main, guardian])
    #expect(plan.items.count == 4)
    try await env.library.execute(plan)
    #expect([root, child, attached, approval].allSatisfy { !exists($0) })
    #expect(exists(retained))
    let threads = try state.rows("SELECT id FROM threads")
    #expect(threads.map { $0["id"] } == [fork])
    let left = try db.rows("SELECT host_id,thread_id FROM local_thread_catalog ORDER BY host_id")
    #expect(left == [["host_id": "local", "thread_id": fork], ["host_id": "remote", "thread_id": main]])
    #expect(try db.rows("SELECT catalog_revision FROM local_thread_catalog_metadata").first?["catalog_revision"] == "51")
    #expect(try String(contentsOf: log, encoding: .utf8) == "普通记录 \(main)\n\(phrase) \(fork)\n")
}

@Test func codexBlocksDependentForkBeforeTouchingSides() async throws {
    let env = try TemporaryLibrary()
    let db = try env.initializeCodex()
    let main = uuid(), side = uuid(), fork = uuid()
    let file = try env.codex(main, db: db)
    let attachment = try env.codex(side, db: db, extra: ["attached_thread": true, "forked_from_id": main])
    let lines = try Data(contentsOf: file).split(separator: 10)
    let end = lines.prefix(2).reduce(0) { $0 + $1.count + 1 }
    let other = try env.codex(fork, db: db, extra: [
        "forked_from_id": main,
        "history_base": ["thread_id": main, "end_ordinal_exclusive": 2, "end_byte_offset": end] as Object,
    ])
    let plan = try await env.library.prepare([SessionID(.codex, main)])
    #expect(!plan.blockers.isEmpty)
    await #expect(throws: LibraryError.self) { try await env.library.execute(plan) }
    #expect([file, attachment, other].allSatisfy(exists))
    let snapshot = try await env.library.scan()
    let row = try #require(snapshot.sessions.first { $0.id.value == fork })
    let transcript = try Transcript.read(row)
    #expect(transcript.warnings.isEmpty)
    #expect(transcript.messages.map(\.text) == ["第一条提问", "第一条提问", "这里是回答"])
    #expect(row.matches("codex resume " + fork))
    let search = TranscriptIndex()
    let hit = try await search.search("这里是回答", in: [row])
    #expect(hit.matches[row.id] != nil)
}

@Test func codexRejectsUnexpectedNativeCascade() async throws {
    let env = try TemporaryLibrary()
    let db = try env.initializeCodex()
    let main = uuid(), other = uuid()
    let file = try env.codex(main, db: db)
    let preserved = try env.codex(other, db: db)
    try db.execute("INSERT INTO thread_spawn_edges(parent_thread_id,child_thread_id,status) VALUES(?,?,'closed')", [main, other])
    let plan = try await env.library.prepare([SessionID(.codex, main)])
    #expect(plan.blockers.contains { $0.contains(other) })
    #expect(exists(file) && exists(preserved))
}
