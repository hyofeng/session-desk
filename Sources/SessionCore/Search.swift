import Foundation

public struct SearchResults: Sendable {
    public internal(set) var matches = [SessionID: String]()
    public internal(set) var failedCount = 0
    public internal(set) var finished = 0
    public let total: Int
}

public actor TranscriptIndex {
    private struct Entry: Sendable {
        let text: String
        let complete: Bool
        let folded: String

        init(text: String, complete: Bool) {
            self.text = text
            self.complete = complete
            folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }

        static func read(_ session: Session) throws -> Entry {
            do {
                let transcript = try Transcript.read(session)
                let text = transcript.messages.lazy.filter { $0.role != .progress }.map(\.text).joined(separator: "\n")
                return Entry(text: text, complete: transcript.warnings.isEmpty)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return Entry(text: "", complete: false)
            }
        }

        func snippet(_ query: String, foldedQuery: String) -> String? {
            guard folded.range(of: foldedQuery, options: .literal) != nil else { return nil }
            guard let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
            let from = text.index(range.lowerBound, offsetBy: -15, limitedBy: text.startIndex) ?? text.startIndex
            return (from == text.startIndex ? "" : "…") + String(text[from...].prefix(140)).abbreviated(120)
        }
    }

    private var cache = [SessionID: (revision: [FileStamp], entry: Entry)]()
    public init() {}

    public func removeMissing(in sessions: [Session]) {
        let ids = Set(sessions.map(\.id))
        cache = cache.filter { ids.contains($0.key) && $0.value.entry.complete }
    }

    public func search(
        _ query: String, in sessions: [Session],
        progress: (@Sendable (SearchResults) async -> Void)? = nil
    ) async throws -> SearchResults {
        var result = SearchResults(total: sessions.count)
        var last = ContinuousClock.now
        let foldedQuery = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        var pending = sessions.makeIterator()
        // 只在内存缓存可见的问答。带历史警告的正文保留警告状态，刷新时丢弃。
        try await withThrowingTaskGroup(of: (Session, Entry).self) { group in
            func enqueue(_ session: Session) {
                let old = cache[session.id]
                group.addTask {
                    try Task.checkCancellation()
                    if let old, old.revision == session.revision { return (session, old.entry) }
                    return try (session, Entry.read(session))
                }
            }
            for _ in 0..<3 {
                if let next = pending.next() { enqueue(next) }
            }
            for try await (session, entry) in group {
                try Task.checkCancellation()
                if let next = pending.next() { enqueue(next) }
                if entry.complete || !entry.text.isEmpty { cache[session.id] = (session.revision, entry) }
                if !entry.complete { result.failedCount += 1 }
                result.finished += 1
                result.matches[session.id] = entry.snippet(query, foldedQuery: foldedQuery)
                let now = ContinuousClock.now
                if now - last >= .milliseconds(180) || result.finished == result.total {
                    await progress?(result)
                    last = now
                }
            }
        }
        try Task.checkCancellation()
        return result
    }
}
