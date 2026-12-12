#if os(Windows)
import CSessionStream
#else
import CryptoKit
#endif
import Foundation

public struct SessionID: Hashable, Sendable, Comparable {
    public let provider: Provider
    public let value: String

    // 来自不同安装、项目或文件的同名 ID 不能共享选中、收藏或删除状态。
    private let source: String
    var hasSource: Bool { !source.isEmpty }

    public init(_ provider: Provider, _ value: String, source: URL? = nil) {
        self.source = source.map(Self.fingerprint) ?? ""
        self.provider = provider
        self.value = value
    }

    private static func fingerprint(_ url: URL) -> String {
        #if os(Windows)
        let path = url.diskPath
        var digest = [UInt8](repeating: 0, count: 32)
        let ok = path.withCString { sd_windows_hash($0, path.utf8.count, &digest) }
        precondition(ok == 1, "Windows SHA-256 unavailable")
        return Data(digest).base64EncodedString()
        #else
        return Data(SHA256.hash(data: Data(url.path.utf8))).base64EncodedString()
        #endif
    }

    public var storageKey: String { provider.rawValue + ":" + value + (source.isEmpty ? "" : ":" + source) }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.storageKey < rhs.storageKey
    }
}

public enum Relation: String, Sendable {
    case main = "主对话"
    case fork = "独立分叉"
    case child = "子代理"
    case side = "侧边对话"
    case guardian = "审批对话"
    case btw = "BTW 旁支"
    case rewind = "回退版本"
    case subagent = "独立子代理"
}

struct Segment: Equatable, Sendable {
    let file: URL
    var endByte: Int?
    var endOrdinal: Int?
}

public struct Session: Identifiable, Equatable, Sendable {
    public let id: SessionID
    public var provider: Provider { id.provider }
    public var title: String
    public var preview: String
    public var project: String
    public var updated: Date
    public var created: Date?
    public var model = ""
    public var archived = false
    public var relation: Relation = .main
    public var parent: SessionID?
    public var isNested = false
    public var aliases: [String] = []
    public var relatedCount = 0
    public var byteCount: Int64
    public let file: URL
    var parts: [Segment] = []
    var transcriptWarning: String?
    var revision: [FileStamp] = []

    var store: SessionStore?
    var desktopLinked = false
    public var client: Provider { desktopLinked ? .claudeDesktop : provider }
    public var edition: String {
        if provider == .agy && store == nil { return "CLI" }
        return store?.edition ?? ""
    }
    public var isDatabase: Bool { store?.kind == .database }
    public var canDelete: Bool { client.canDelete && store?.kind != .antigravityTranscript }
    public var resumeCommand: String? { client.resumeCommand(for: self) }

    public var projectName: String {
        project.isEmpty ? "未标记项目" : (project.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
    }

    public var displayTitle: String {
        if !title.isEmpty { return title }
        if !preview.isEmpty { return preview }
        return "\(relation.rawValue) · \(id.value.prefix(8))"
    }

    public func matches(_ text: String) -> Bool {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return true }
        if let range = query.firstMatch(of: /[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}/) {
            let uuid = range.output.lowercased()
            return id.value.lowercased() == uuid || aliases.contains(uuid) || id.value.localizedCaseInsensitiveContains(query)
        }
        return [title, preview, project, id.value, model, provider.name, client.name, edition, file.path].contains {
            $0.localizedCaseInsensitiveContains(query)
        } || aliases.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

public struct LibrarySnapshot: Sendable {
    public let sessions: [Session]
    public let warnings: [String]
    public let scannedAt: Date

    public init(sessions: [Session] = [], warnings: [String] = []) {
        self.sessions = sessions.sorted {
            $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated
        }
        self.warnings = warnings
        self.scannedAt = Date()
    }
}

public struct Message: Identifiable, Sendable, Equatable {
    public enum Role: Sendable { case user, assistant, progress }
    public let id: Int
    public let role: Role
    public let text: String
    public let time: Date?
}

public struct Transcript: Sendable {
    public var messages: [Message] = []
    public var warnings: [String] = []

    public init() {}

    public func markdown(for session: Session, includeProgress: Bool) -> String {
        var lines = ["# " + session.displayTitle, session.client.name + " · " + session.project, session.id.value]
        lines += warnings.map { "> " + $0 }
        for message in messages where includeProgress || message.role != .progress {
            let author = switch message.role {
            case .user: "我"
            case .assistant: session.client.name
            case .progress: session.client.name + " · 进度"
            }
            let time = message.time.map { " · " + $0.ISO8601Format() } ?? ""
            lines.append("## " + author + time)
            lines.append(message.text)
        }
        return lines.joined(separator: "\n\n") + "\n"
    }
}

struct LibraryError: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

// 一条关系只在能追溯到可见上级时才折叠。孤儿节点和环始终保留入口。
func organize(_ rows: [Session], parents: [String: String]) -> [Session] {
    var result = rows
    let indices = Dictionary(uniqueKeysWithValues: result.indices.map { (result[$0].id.value, $0) })
    for i in result.indices {
        let row = result[i]
        var seen: Set<String> = [row.id.value]
        var parent = parents[row.id.value]
        var ancestor: SessionID?
        while let sid = parent {
            guard seen.insert(sid).inserted else {
                ancestor = nil
                break
            }
            if let index = indices[sid] {
                result[index].relatedCount += 1
                if ancestor == nil { ancestor = result[index].id }
            }
            parent = parents[sid]
        }
        result[i].parent = ancestor
        result[i].isNested = ancestor != nil
    }
    return result
}

func descendants(_ start: Set<String>, parents: [String: String]) -> Set<String> {
    let children = Dictionary(grouping: parents.keys, by: { parents[$0] ?? "" })
    var seen = start
    var pending = Array(start)
    while let parent = pending.popLast() {
        for child in children[parent] ?? [] where seen.insert(child).inserted {
            pending.append(child)
        }
    }
    return seen
}
