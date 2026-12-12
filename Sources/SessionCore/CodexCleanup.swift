import Foundation

private let approvalPhrase = "The following is the Codex agent history whose request action you are assessing"

extension DeletionPlan {
    func deleteCodex(_ locations: Locations) throws {
        guard let cli = executable else { throw LibraryError("无法执行 Codex 原生删除") }
        var completed = Set<String>()
        var roots = Set<String>()
        var errors = [String]()
        let root = locations.codex
        for batch in batches {
            do {
                for item in items where item.id.provider == .codex && batch.members.contains(item.id.value) {
                    for path in item.files {
                        guard try FileStamp.read(path) == stamps[path] else {
                            throw LibraryError("Codex 正在更新对话，已停止后续删除。")
                        }
                    }
                }
                let result = try runCommand(cli, ["delete", "--force", batch.root], locations: locations)
                guard result.status == 0 else {
                    throw LibraryError("Codex 删除失败 · \(batch.root)\n" + String(result.output.suffix(420)))
                }
                let paths = items.filter { $0.id.provider == .codex && batch.members.contains($0.id.value) }.flatMap(\.files)
                if try paths.contains(where: { try FileStamp.read($0) != nil }) {
                    throw LibraryError("原生命令已返回成功，但仍有对话文件残留，请刷新并核实。")
                }
                completed.formUnion(batch.members)
                roots.insert(batch.root)
            } catch {
                errors.append(error.localizedDescription)
                break
            }
        }
        if !completed.isEmpty {
            for name in ["codex.db", "codex-dev.db"] {
                do { try cleanCatalog(root.appending(path: "sqlite/" + name), ids: completed) }
                catch { errors.append(error.localizedDescription) }
            }
            for name in ["history.jsonl", "log/codex-tui.log"] {
                do { try cleanApprovalFile(root.appending(path: name), ids: completed) }
                catch { errors.append(error.localizedDescription) }
            }
            do { try cleanApprovalRows(root.appending(path: "logs_2.sqlite"), roots: roots, ids: completed) }
            catch { errors.append(error.localizedDescription) }
        }
        if !errors.isEmpty { throw LibraryError(errors.joined(separator: "\n")) }
    }

    private func cleanCatalog(_ url: URL, ids: Set<String>) throws {
        guard try FileStamp.read(url) != nil else { return }
        let db = try Database(url, writing: true)
        guard try db.hasTable("local_thread_catalog") else { return }
        try db.transaction {
            var deleted = 0
            for id in ids {
                try db.execute("DELETE FROM local_thread_catalog WHERE host_id = 'local' AND thread_id = ?", [id])
                deleted += db.changes
            }
            if deleted > 0, try db.hasTable("local_thread_catalog_metadata") {
                try db.execute("UPDATE local_thread_catalog_metadata SET catalog_revision = catalog_revision + 1 WHERE id = 1")
            }
        }
    }

    private func cleanApprovalFile(_ url: URL, ids: Set<String>) throws {
        guard let before = try FileStamp.read(url) else { return }
        guard before.regular else { throw LibraryError("审批日志不是普通文件") }
        let data = try Data(contentsOf: url)
        let phrase = Data(approvalPhrase.utf8)
        let needles = ids.map { Data($0.utf8) }
        let kept = filterLines(data) { line in
            line.range(of: phrase) != nil && needles.contains { line.range(of: $0) != nil }
        }
        guard kept.count != data.count else { return }
        guard try FileStamp.file(url) == before else { throw LibraryError("审批日志正在变化，保留原文件。") }
        try kept.write(to: url, options: .atomic)
    }

    private func cleanApprovalRows(_ url: URL, roots: Set<String>, ids: Set<String>) throws {
        guard try FileStamp.read(url) != nil else { return }
        let db = try Database(url, writing: true)
        guard try db.hasTable("logs") else { return }
        try db.transaction {
            // 先缩小至审批日志，再核实线程 ID。普通用户消息里出现 ID 不构成清理依据。
            let rows = try db.rows("""
                SELECT rowid AS log_id, thread_id, feedback_log_body
                FROM logs WHERE instr(feedback_log_body, ?) > 0
                """, [approvalPhrase])
            for row in rows {
                guard let logID = row["log_id"], let body = row["feedback_log_body"] else { continue }
                if roots.contains(row["thread_id"] ?? "") || ids.contains(where: body.contains) {
                    try db.execute("DELETE FROM logs WHERE rowid = ?", [logID])
                }
            }
        }
    }
}
