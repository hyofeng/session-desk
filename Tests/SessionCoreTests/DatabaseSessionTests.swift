import Foundation
import Testing
@testable import SessionCore

@Test func miniMaxUsesOnlyVisibleRuntimeProjection() async throws {
    let env = try TemporaryLibrary()
    let path = env.locations.mcode.appending(path: "v2/sqlite/runtime-state.sqlite")
    _ = try env.database(path, setup: [
        """
        CREATE TABLE local_runtime_sessions (session_id TEXT PRIMARY KEY, title TEXT, workspace_dir TEXT,
          created_at_ms INTEGER, updated_at_ms INTEGER, visibility TEXT, archived INTEGER, parent_session_id TEXT, session_kind TEXT)
        """,
        """
        INSERT INTO local_runtime_sessions VALUES
          ('a','A','/work',1,2,'visible',0,NULL,'chat'), ('b','B','/work',1,2,'visible',0,NULL,'chat'),
          ('c','C','/work',1,2,'hidden',0,NULL,'chat'), ('d','D','/work',1,2,'visible',1,NULL,'chat'),
          ('e','E','/work',1,2,'visible',0,'a','chat'), ('f','F','/work',1,2,'visible',0,NULL,'cron')
        """,
        "CREATE TABLE local_runtime_message_row_migrations(session_id TEXT)",
        "INSERT INTO local_runtime_message_row_migrations VALUES ('a')",
        "CREATE TABLE local_runtime_message_rows(id INTEGER, session_id TEXT, role TEXT, data_json TEXT, created_at_ms INTEGER)",
        #"INSERT INTO local_runtime_message_rows VALUES(1,'a','assistant','{"msg_content":"New"}',123)"#,
        "CREATE TABLE local_runtime_messages(session_id TEXT, display_messages_json TEXT)",
        #"INSERT INTO local_runtime_messages VALUES ('a','[{"role":"user","msg_content":"stale"}]'), ('b','[{"role":"user","msg_content":[{"type":"text","text":"Old"}]}]')"#,
    ])
    let scan = try await env.library.scan()
    #expect(scan.warnings.isEmpty)
    #expect(Set(scan.sessions.map(\.id.value)) == ["a", "b"])
    for row in scan.sessions {
        #expect(row.client == .mcode && row.isDatabase && !row.canDelete)
        #expect(try Transcript.read(row).messages.map(\.text) == [row.id.value == "a" ? "New" : "Old"])
        await #expect(throws: LibraryError.self) { try await env.library.prepare([row.id]) }
    }
    #expect(exists(path))
}

@Test func zcodeVisibilityAndPartSequence() async throws {
    let env = try TemporaryLibrary()
    let db = try env.database(env.home.appending(path: ".zcode/cli/db/db.sqlite"), setup: [
        "CREATE TABLE session(id TEXT, title TEXT, directory TEXT, time_created INTEGER, time_updated INTEGER, parent_id TEXT, task_type TEXT, time_deleted INTEGER)",
        """
        INSERT INTO session VALUES
          ('a','A','/work',1,2,NULL,'interactive',NULL), ('b','B','/work',2,3,'a','fork',NULL),
          ('c','C','/work',2,3,'a','subagent',NULL), ('d','D','/work',2,3,NULL,'interactive',4)
        """,
        "CREATE TABLE message(id TEXT, session_id TEXT, sequence INTEGER, data TEXT)",
        "CREATE TABLE part(id TEXT, message_id TEXT, session_id TEXT, sequence INTEGER, data TEXT)",
        #"INSERT INTO message VALUES ('m','a',1,'{"role":"assistant"}')"#,
        """
        INSERT INTO part VALUES ('p2','m','a',2,'{"type":"text","text":"B"}'), ('p1','m','a',1,'{"type":"text","text":"A"}'),
        ('p3','m','a',3,'{"type":"reasoning","text":"Hidden"}'), ('p4','m','b',1,'{"type":"text","text":"Other"}')
        """,
    ])
    let scan = try await env.library.scan()
    #expect(Set(scan.sessions.map(\.id.value)) == ["a", "b"])
    let item = try #require(scan.sessions.first { $0.id.value == "a" })
    #expect(item.client == .zcode)
    #expect(try Transcript.read(item).messages.map(\.text) == ["A\nB"])
    await #expect(throws: LibraryError.self) { try await env.library.prepare([item.id]) }
    #expect(try db.rows("SELECT id FROM session").count == 4)
}

private func hermesDatabase(_ env: TemporaryLibrary) throws -> URL {
    let url = env.locations.hermes.appending(path: "state.db")
    _ = try env.database(url, setup: [
        "CREATE TABLE sessions(id TEXT PRIMARY KEY, title TEXT, cwd TEXT, started_at REAL, last_activity_at REAL)",
        "INSERT INTO sessions VALUES('one','One','/repo',10,20),('two','Two','/repo',11,21)",
        """
        CREATE TABLE messages(id INTEGER PRIMARY KEY, session_id TEXT, role TEXT, content TEXT, timestamp REAL,
                              active INTEGER, compacted INTEGER, display_metadata TEXT)
        """,
        """
        INSERT INTO messages VALUES
            (1,'one','user',char(0)||'json:[{"type":"text","text":"First"}]',5,1,0,NULL),
            (2,'one','assistant','Second',3,0,1,NULL), (3,'one','assistant','Second',3,1,0,NULL),
            (4,'one','assistant','Deleted',4,0,0,NULL), (5,'one','user','Prompt',6,1,0,'{"model_only":true}'),
            (6,'two','assistant','Keep',7,1,0,NULL)
        """,
    ])
    return url
}

@Test func hermesStructuredContentAndFileCoexist() async throws {
    let env = try TemporaryLibrary()
    let url = try hermesDatabase(env)
    let other = try env.write([
        ["type": "init", "sessionId": "three", "directory": "/workspace"],
        ["type": "message", "message": ["role": "assistant", "content": "Legacy"]],
    ], to: env.locations.hermes.appending(path: "sessions/three.jsonl"))
    let scan = try await env.library.scan()
    #expect(scan.sessions.count == 3)
    let row = try #require(scan.sessions.first { $0.id.value == "one" })
    let legacy = try #require(scan.sessions.first { $0.id.value == "three" })
    #expect(try Transcript.read(row).messages.map(\.text) == ["First", "Second"])
    #expect(try Transcript.read(legacy).messages.map(\.text) == ["Legacy"])
    let preview = try await env.library.prepare([row.id, legacy.id])
    #expect(preview.fileCount == 1 && preview.items.filter { $0.database != nil }.count == 1)
    try await env.library.execute(preview)
    #expect(exists(url) && !exists(other))
    let db = try Database(url)
    #expect(try db.rows("SELECT id FROM sessions") == [["id": "two"]])
    #expect(try db.rows("SELECT content FROM messages") == [["content": "Keep"]])
}

@Test func databaseTransactionRollsBackAndRejectsStalePlans() async throws {
    let env = try TemporaryLibrary()
    let url = try hermesDatabase(env)
    let scan = try await env.library.scan()
    let ids = Set(scan.sessions.map(\.id))
    let stale = try await env.library.prepare(ids)
    do {
        let db = try Database(url, writing: true)
        try db.execute("UPDATE sessions SET title = 'New title' WHERE id = 'one'")
        try db.execute("CREATE TRIGGER protect BEFORE DELETE ON sessions WHEN OLD.id = 'two' BEGIN SELECT RAISE(ABORT, 'protected'); END")
    }
    await #expect(throws: LibraryError.self) { try await env.library.execute(stale) }
    let preview = try await env.library.prepare(ids)
    await #expect(throws: LibraryError.self) { try await env.library.execute(preview) }
    let db = try Database(url)
    #expect(try db.rows("SELECT id FROM sessions").count == 2)
    #expect(try db.rows("SELECT id FROM messages").count == 6)
}

@Test func openCodeMixedSchemaAndSplitContent() async throws {
    let env = try TemporaryLibrary()
    let path = env.locations.openCodeDB
    _ = try env.database(path, setup: [
        "CREATE TABLE session (id TEXT PRIMARY KEY, title TEXT, directory TEXT, time_created INTEGER,time_updated INTEGER)",
        "CREATE TABLE session_v2 (id TEXT PRIMARY KEY, title TEXT, directory TEXT, time_created INTEGER,time_updated INTEGER)",
        "CREATE TABLE session_message(id TEXT, session_id TEXT, type TEXT, seq INTEGER, time_created INTEGER, time_updated INTEGER, data TEXT)",
        "CREATE TABLE session_part(message_id TEXT, session_id TEXT, ordinal INTEGER, type TEXT, data TEXT)",
        "CREATE TABLE message(id TEXT, session_id TEXT, time_created INTEGER, data TEXT)",
        "CREATE TABLE part(id TEXT, session_id TEXT, message_id TEXT, time_created INTEGER, data TEXT)",
        "CREATE TABLE event_sequence(aggregate_id TEXT)",
        "CREATE TABLE kv(key TEXT, value TEXT, time_created INTEGER, time_updated INTEGER)",
        #"INSERT INTO kv VALUES ('migration.v1-v2','{"phase":"completed"}',1,9)"#,
        "INSERT INTO session VALUES ('ses_a','Old','/work',1,2),('ses_b','V1','/work',1,12),('ses_migrated','Hidden','/work',1,4)",
        "INSERT INTO session_v2 VALUES ('ses_a','New','/work',1,10),('ses_keep','Keep','/work',1,4)",
        """
        INSERT INTO session_message VALUES
        ('a1','ses_a','user',1,5,5,'{"text":"问"}'),
        ('a2','ses_a','assistant',2,7,10,'{"content":[{"type":"text","text":"尾"}]}')
        """,
        #"INSERT INTO session_part VALUES ('a2','ses_a',1,'text','{"text":"答"}'),('k','ses_keep',1,'text','{"text":"keep"}')"#,
        #"INSERT INTO message VALUES ('a0','ses_a',2,'{"role":"user"}'),('b0','ses_b',3,'{"role":"assistant"}')"#,
        #"INSERT INTO part VALUES ('p1','ses_b','b0',4,'{"type":"text","text":"V1 text"}')"#,
        "INSERT INTO event_sequence VALUES ('ses_a'), ('ses_b')",
    ])
    let scan = try await env.library.scan()
    #expect(scan.warnings.isEmpty)
    #expect(Set(scan.sessions.map(\.id.value)) == ["ses_a", "ses_b", "ses_keep"])
    let first = try #require(scan.sessions.first { $0.id.value == "ses_a" })
    let second = try #require(scan.sessions.first { $0.id.value == "ses_b" })
    #expect(first.title == "New")
    #expect(try Transcript.read(first).messages.map(\.text) == ["问", "答\n尾"])
    #expect(try Transcript.read(second).messages.map(\.text) == ["V1 text"])
    let plan = try await env.library.prepare([first.id])
    #expect(plan.fileCount == 0 && plan.items.first?.database == path)
    try await env.library.execute(plan)
    let db = try Database(path)
    #expect(try db.rows("SELECT id FROM session_v2") == [["id": "ses_keep"]])
    #expect(try db.rows("SELECT id FROM session WHERE id = 'ses_a'").isEmpty)
    #expect(try db.rows("SELECT session_id FROM message") == [["session_id": "ses_b"]])
    #expect(try db.rows("SELECT session_id FROM session_part") == [["session_id": "ses_keep"]])
    #expect(try db.rows("SELECT aggregate_id FROM event_sequence") == [["aggregate_id": "ses_b"]])
}

@Test func openCodeLegacyAndPathChecks() async throws {
    let env = try TemporaryLibrary()
    let storage = env.locations.openCode.appending(path: "storage")
    let metadata = try env.write([["id": "ses_a", "directory": "/project"]], to: storage.appending(path: "session/x/ses_a.json"))
    let message = try env.write([["id": "msg_a", "role": "assistant", "sessionID": "ses_a"]], to: storage.appending(path: "message/ses_a/msg_a.json"))
    let part = try env.write([["type": "text", "messageID": "msg_a", "text": "Hello"]], to: storage.appending(path: "part/msg_a/a.json"))
    let preserved = try env.write([["type": "text", "text": "Keep"]], to: storage.appending(path: "part/msg_b/b.json"))
    let snap = try await env.library.scan()
    let row = try #require(snap.sessions.first)
    #expect(try Transcript.read(row).messages.map(\.text) == ["Hello"])
    let plan = try await env.library.prepare([row.id])
    try env.write([["id": "../msg_b", "role": "user"]], to: message)
    await #expect(throws: LibraryError.self) { try await env.library.execute(plan) }
    #expect([metadata, message, part, preserved].allSatisfy(exists))
    try env.write([["id": "msg_a", "role": "assistant"]], to: message)
    let again = try await env.library.prepare([row.id])
    try await env.library.execute(again)
    #expect(!exists(message) && !exists(metadata) && !exists(part) && exists(preserved))
}

@Test func sqlitePreviewReportsPreservedLegacyCopy() async throws {
    let env = try TemporaryLibrary()
    _ = try hermesDatabase(env)
    let old = try env.write([
        ["type": "session", "id": "one", "title": "legacy"],
        ["role": "user", "content": "older source"],
    ], to: env.locations.hermes.appending(path: "sessions/one.jsonl"))
    let initial = try await env.library.scan()
    let first = try #require(initial.sessions.first { $0.id.value == "one" })
    let plan = try await env.library.prepare([first.id])
    #expect(initial.sessions.count == 2 && first.isDatabase && plan.retainedFiles == [old])
    try await env.library.execute(plan)
    let list = try await env.library.scan()
    #expect(exists(old))
    #expect(list.sessions.first { $0.id.value == "one" }?.title == "legacy")
}
