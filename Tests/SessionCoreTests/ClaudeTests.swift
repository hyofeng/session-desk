import Foundation
import Testing
@testable import SessionCore

@Test func claudeAliasesBranchesAndCopies() async throws {
    let env = try TemporaryLibrary()
    let main = uuid(), old = uuid(), child = uuid(), nested = uuid(), keep = uuid()
    let file = try env.claude(main)
    let duplicate = try env.claude(main, in: "copy")
    let previous = try env.claude(old, project: "/unrelated")
    let branch = try env.claude(child)
    let leaf = try env.claude(nested)
    let other = try env.claude(keep)
    let sidecar = try env.write(Data("attachment".utf8), to: file.deletingPathExtension().appending(path: "subagents/notes.txt"))
    let folder = env.locations.desktop.appending(path: "install")
    let metadata = try env.write([["sessionId": "local_root", "cliSessionId": main, "title": "桌面标题",
                                   "rewindEdges": [["parent": old, "child": main]]]], to: folder.appending(path: "local_main.json"))
    for (id, local, parent) in [(child, "local_child", "local_root"), (nested, "local_nested", "local_child")] {
        try env.write([["sessionId": local, "cliSessionId": id, "spawnedFrom": ["btw": true, "sessionId": parent]]],
                      to: folder.appending(path: local + ".json"))
    }
    let preserved = try env.write([["cliSessionId": keep, "sessionId": "local_keep",
                                    "spawnedFrom": ["btw": false, "sessionId": "local_root"]]],
                                  to: folder.appending(path: "local_keep.json"))
    let scheduled = try env.write([["cliSessionId": main]], to: folder.appending(path: "scheduled-tasks.json"))
    let snapshot = try await env.library.scan()
    #expect(snapshot.warnings.isEmpty)
    #expect(snapshot.sessions.count == 4)
    #expect(snapshot.sessions.filter { !$0.isNested }.count == 2)
    let row = try #require(snapshot.sessions.first { $0.id.value == main })
    #expect(row.title == "桌面标题")
    #expect(row.matches(old))
    #expect(row.project == "/项目/目录")
    #expect(row.relatedCount == 2)
    let detail = try Transcript.read(row)
    #expect(detail.messages.map(\.text) == ["需要检查的内容", "回答"])
    #expect(detail.messages.first?.time != nil)
    let preview = try await env.library.prepare([row.id, SessionID(.claude, child)])
    #expect(preview.blockers.isEmpty)
    #expect(Set(preview.items.map(\.id.value)) == [main, old, child, nested])
    #expect(exists(previous) && exists(branch) && exists(metadata))
    try await env.library.execute(preview)
    #expect([file, duplicate, previous, branch, leaf, metadata, sidecar].allSatisfy { !exists($0) })
    #expect([preserved, scheduled, other].allSatisfy(exists))
    let after = try await env.library.scan()
    #expect(after.sessions.map(\.id.value) == [keep])
}

@Test func stalePreviewAndSymlinksNeverDelete() async throws {
    let env = try TemporaryLibrary()
    let id = uuid()
    let file = try env.claude(id)
    let key = SessionID(.claude, id)
    let plan = try await env.library.prepare([key])
    let copy = try env.claude(id, in: "new")
    await #expect(throws: LibraryError.self) { try await env.library.execute(plan) }
    #expect(exists(file) && exists(copy))
    let changed = try await env.library.prepare([key])
    _ = try env.claude(id, project: "/写入了新消息")
    await #expect(throws: LibraryError.self) { try await env.library.execute(changed) }
    let outside = try env.write(Data("must survive".utf8), to: env.home.appending(path: "other/keep.txt"))
    try FileManager.default.createSymbolicLink(at: file.deletingPathExtension(), withDestinationURL: outside.deletingLastPathComponent())
    await #expect(throws: LibraryError.self) { try await env.library.prepare([key]) }
    #expect(exists(outside) && exists(file))
}

@Test func matchingOldPromptNeverGroupsIndependentSessions() async throws {
    let env = try TemporaryLibrary()
    let a = uuid(), b = uuid()
    let main = try env.claude(a)
    let other = try env.claude(b)
    let plan = try await env.library.prepare([SessionID(.claude, a)])
    #expect(plan.items.count == 1)
    try await env.library.execute(plan)
    #expect(!exists(main) && exists(other))
}
