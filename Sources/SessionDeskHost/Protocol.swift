import Foundation
import SessionCore

// 只交换当前扫描产生的稳定键。外部不能传入文件路径、删除计划或任意命令。
struct Request: Decodable, Sendable {
    enum Action: String, Decodable { case scan, read, search, cancelSearch, export, prepare, confirm, discard }
    let id: Int
    let action: Action
    var key: String?
    var keys: [String]?
    var query: String?
    var ticket: String?
    var includeProgress: Bool?
}

struct Response: Encodable, Sendable {
    let id: Int
    var error: String?
    var progress: Int?
    var total: Int?
    var clients: [ClientInfo]?
    var sessions: [SessionInfo]?
    var warnings: [String]?
    var messages: [ChatLine]?
    var matches: [String: String]?
    var failures: Int?
    var markdown: String?
    var preview: Preview?
    var removed: [String]?
}

struct ClientInfo: Encodable {
    let id: String, name: String, note: String
    let canDelete: Bool
    let paths: [String]
}

struct SessionInfo: Encodable {
    let key: String, id: String, client: String, title: String, preview: String, project: String
    let path: String, model: String, edition: String, relation: String
    let parent: String?, resume: String?
    let aliases: [String]
    let relatedCount: Int
    let bytes: Int64
    let archived: Bool, nested: Bool, canDelete: Bool, database: Bool
    let created: Date?, updated: Date

    init(_ row: Session) {
        key = row.id.storageKey
        id = row.id.value
        client = row.client.rawValue
        title = row.displayTitle
        preview = row.preview
        project = row.project
        path = row.file.diskPath
        model = row.model
        edition = row.edition
        relation = row.relation.rawValue
        parent = row.parent?.storageKey
        resume = row.resumeCommand
        aliases = row.aliases
        relatedCount = row.relatedCount
        bytes = row.byteCount
        archived = row.archived
        nested = row.isNested || row.relation == .guardian
        canDelete = row.canDelete
        database = row.isDatabase
        created = row.created
        updated = row.updated
    }
}

struct ChatLine: Encodable {
    let role: String, text: String
    let time: Date?

    init(_ message: Message) {
        role = switch message.role {
        case .user: "user"
        case .assistant: "assistant"
        case .progress: "progress"
        }
        text = message.text
        time = message.time
    }
}

struct Preview: Encodable {
    struct Item: Encodable {
        let id: String, name: String, title: String, relation: String, project: String
        let files: [String]
        let database: String?
        let selected: Bool
    }

    let ticket: String?
    let count: Int, files: Int
    let bytes: Int64
    let blockers: [String], preserved: [String], retained: [String]
    let items: [Item]

    init(_ plan: DeletionPlan, ticket: String?) {
        self.ticket = ticket
        count = plan.selection.count
        files = plan.fileCount
        bytes = plan.totalBytes
        blockers = plan.blockers
        preserved = plan.preserved
        retained = plan.retainedFiles.map(\.diskPath)
        items = plan.items.map { item in
            Item(id: item.id.value, name: item.id.provider.name, title: item.title,
                 relation: item.relation.rawValue, project: item.project,
                 files: item.files.map(\.diskPath), database: item.database?.diskPath,
                 selected: plan.selection.contains(item.id))
        }
    }
}
