import Foundation

extension SessionLibrary {
    // 调用者只能提交生成过的计划，不能传入待删文件路径。
    public func execute(_ confirmed: DeletionPlan) throws {
        guard confirmed.blockers.isEmpty, !confirmed.items.isEmpty else {
            throw LibraryError("存在阻止删除的条件，请重新预览。")
        }
        try Task.checkCancellation()
        let current = try prepare(confirmed.selection)
        guard current == confirmed else {
            throw LibraryError("确认期间对话、关联关系或占用状态已发生变化。本次未删除，请刷新后重新预览。")
        }
        // 批量预览和占用检查本身也需要时间，在首次写入前核对所有来源。
        for (url, stamp) in current.stamps.merging(current.shared, uniquingKeysWith: { a, _ in a }) {
            guard try FileStamp.read(url) == stamp else {
                throw LibraryError("检查期间有文件发生变化。本次未删除，请刷新后重新预览。")
            }
        }
        for provider in current.providers {
            do {
                switch provider {
                case .codex: try current.deleteCodex(locations)
                case .claude: try current.deleteClaude()
                case .agy: try current.deleteAgy(locations)
                default: try current.deleteStores(provider)
                }
            } catch {
                throw LibraryError("\(provider.name) 清理中断，部分操作可能已生效。请核对刷新后的列表。\n" + error.localizedDescription)
            }
        }
    }
}

extension DeletionPlan {
    func deleteClaude() throws {
        for file in claudeMetadata + claudeTranscripts {
            guard try FileStamp.file(file) == stamps[file] else { throw LibraryError("Claude 会话文件已变化") }
        }
        for file in claudeMetadata { try FileManager.default.removeItem(at: file) }
        for file in claudeTranscripts {
            let directory = file.deletingPathExtension()
            if let stamp = stamps[directory] {
                guard try FileStamp.read(directory) == stamp, stamp.directory else {
                    throw LibraryError("Claude 附属目录已变化")
                }
                try FileManager.default.removeItem(at: directory)
            }
            try FileManager.default.removeItem(at: file)
        }
    }
}
