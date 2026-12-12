import Foundation
import Testing
@testable import SessionCore

final class TemporaryLibrary {
    let locations: Locations
    let library: SessionLibrary
    var home: URL { locations.home }

    init() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SessionDesk-\(UUID().uuidString)")
        #if os(Windows)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        #else
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        #endif
        locations = Locations(home: root)
        library = SessionLibrary(locations: locations)
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func makeDir(_ path: URL) throws {
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    }

    @discardableResult
    func write(_ data: Data, to path: URL) throws -> URL {
        try makeDir(path.deletingLastPathComponent())
        try data.write(to: path)
        return path
    }

    @discardableResult
    func write(_ rows: [Object], to path: URL) throws -> URL {
        var bytes = Data()
        for row in rows {
            bytes.append(try JSONSerialization.data(withJSONObject: row, options: .sortedKeys))
            bytes.append(10)
        }
        return try write(bytes, to: path)
    }

    func database(_ url: URL, setup: [String]) throws -> Database {
        try write(Data(), to: url)
        let db = try Database(url, writing: true)
        for sql in setup { try db.execute(sql) }
        return db
    }

    func claude(_ id: String, in directory: String = "main", project: String = "/项目/目录") throws -> URL {
        let file = locations.claude.appending(path: directory + "/" + id + ".jsonl")
        return try write([
            ["type": "user", "isMeta": true, "message": ["content": "环境"], "cwd": "/old", "sessionId": uuid()],
            ["type": "user", "message": ["content": [["type": "text", "text": "需要检查的内容"]]],
             "cwd": project, "sessionId": id, "timestamp": "2026-02-05T14:03:01.120Z"],
            ["type": "assistant", "message": ["model": "claude", "content": [
                ["type": "thinking", "thinking": "不可见"], ["type": "text", "text": "回答"],
            ]]],
            ["type": "custom-title", "sessionId": id, "customTitle": "文件标题"],
        ], to: file)
    }

    func initializeCodex() throws -> Database {
        let cli = try #require(codexExecutable())
        try makeDir(locations.codex)
        _ = try runCommand(cli, ["delete", "--force", uuid()], locations: locations)
        return try Database(locations.codex.appending(path: "state_5.sqlite"), writing: true)
    }

    @discardableResult
    func codex(_ id: String, db: Database, extra: Object = [:], archived: Bool = false, compressed: Bool = false) throws -> URL {
        let directory = archived ? "archived_sessions" : "sessions/2026/07/13"
        let path = locations.codex.appending(path: directory + "/rollout-2026-07-13T00-00-00-" + id + ".jsonl")
        let timestamp = "2026-07-13T00:00:00.000Z"
        let meta: Object = [
            "id": id, "cwd": home.path, "originator": "codex-tui", "cli_version": "0.145.0",
            "timestamp": timestamp, "source": "cli", "model_provider": "openai",
            "thread_source": "user", "history_mode": "legacy", "memory_mode": "disabled",
        ].merging(extra) { _, new in new }
        try write([
            ["timestamp": timestamp, "type": "session_meta", "payload": meta],
            ["timestamp": timestamp, "type": "response_item", "payload": [
                "type": "message", "role": "user", "content": [
                    ["type": "input_text", "text": "# AGENTS.md instructions for test"],
                    ["type": "input_text", "text": "<environment_context>env</environment_context>第一条提问"],
                ],
            ]],
            ["timestamp": timestamp, "type": "event_msg", "payload": ["type": "user_message", "message": "第一条提问"]],
            ["timestamp": timestamp, "type": "response_item", "payload": [
                "type": "message", "role": "assistant", "phase": "final_answer",
                "content": [["type": "output_text", "text": "这里是回答"]],
            ]],
        ], to: path)
        try db.execute("""
            INSERT INTO threads (id, rollout_path, created_at, updated_at, source, model_provider, cwd, title,
            sandbox_policy, approval_mode, cli_version, first_user_message, archived) VALUES (
            ?,?,1,2,'cli','openai',?,'测试对话','{"type":"disabled"}','never','0.145.0','第一条提问',?)
            """, [id, path.diskPath, home.diskPath, archived ? "1" : "0"])
        if compressed {
            let bin = try #require(installedTool("zstd"))
            let result = try runCommand(bin, ["-q", "--rm", path.diskPath], locations: locations)
            try #require(result.status == 0)
            return path.appendingPathExtension("zst")
        }
        return path
    }
}

func uuid() -> String { UUID().uuidString.lowercased() }

func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
