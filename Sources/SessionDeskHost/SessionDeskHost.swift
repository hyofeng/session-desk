import Dispatch
import Foundation
import SessionCore

struct RequestError: LocalizedError {
    var errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// 每个 Windows 窗口拥有一个子进程。扫描、核对和删除串行执行，全文检索可随时取消。
@MainActor final class SessionServer {
    private let locations: Locations
    private let library: SessionLibrary
    private let index = TranscriptIndex()
    private var snapshot = [String: Session]()
    private var pending: (ticket: String, plan: DeletionPlan)?
    private var searchTask: Task<Void, Never>?
    private let send: (Response) -> Void

    init(locations: Locations, send: @escaping (Response) -> Void) {
        self.locations = locations
        self.library = SessionLibrary(locations: locations)
        self.send = send
    }

    private func lookup(_ key: String?) throws -> Session {
        guard let key, let item = snapshot[key] else { throw RequestError("会话不在当前列表中，请刷新") }
        return item
    }

    func receive(_ request: Request) async {
        var reply = Response(id: request.id)
        do {
            switch request.action {
            case .scan:
                searchTask?.cancel()
                pending = nil
                let scan = try await library.scan()
                var next = [String: Session]()
                for row in scan.sessions {
                    guard next.updateValue(row, forKey: row.id.storageKey) == nil else {
                        throw RequestError("来源标识重复，无法确认会话身份")
                    }
                }
                snapshot = next
                await index.removeMissing(in: scan.sessions)
                reply.sessions = scan.sessions.map(SessionInfo.init)
                reply.warnings = scan.warnings
                reply.clients = Provider.allCases.map { provider in
                    let paths: [URL]
                    do { paths = try locations.paths(for: provider) }
                    catch { paths = [] } // 对应目录错误已包含在 scan.warnings 中。
                    return ClientInfo(id: provider.rawValue, name: provider.name, note: provider.managementNote,
                                      canDelete: provider.canDelete, paths: paths.map(\.diskPath))
                }
            case .read, .export:
                let row = try lookup(request.key)
                let detail = try await SessionLibrary.read(row)
                if request.action == .read {
                    reply.messages = detail.messages.map(ChatLine.init)
                    reply.warnings = detail.warnings
                } else {
                    reply.markdown = detail.markdown(for: row, includeProgress: request.includeProgress ?? false)
                }
            case .search:
                guard let query = request.query, !query.isEmpty else { throw RequestError("缺少搜索词") }
                let targets = try (request.keys ?? []).map { try lookup($0) }
                searchTask?.cancel()
                searchTask = Task {
                    var result = Response(id: request.id)
                    do {
                        let hits = try await index.search(query, in: targets) { progress in
                            if !Task.isCancelled {
                                await self.report(request.id, progress: progress)
                            }
                        }
                        try Task.checkCancellation()
                        result.matches = Self.snippets(hits)
                        result.failures = hits.failedCount
                    } catch is CancellationError { result.error = "搜索已取消" }
                    catch { result.error = error.localizedDescription }
                    send(result)
                }
                return
            case .cancelSearch:
                searchTask?.cancel()
            case .prepare:
                pending = nil
                let selected = try (request.keys ?? []).map { try lookup($0) }
                let plan = try await library.prepare(Set(selected.map(\.id)))
                if plan.blockers.isEmpty { pending = (UUID().uuidString, plan) }
                reply.preview = Preview(plan, ticket: pending?.ticket)
            case .discard:
                pending = nil
            case .confirm:
                let captured = pending
                pending = nil
                guard let captured, request.ticket == captured.ticket else {
                    throw RequestError("预览已失效，请重新核对删除范围")
                }
                searchTask?.cancel()
                try await library.execute(captured.plan)
                let removed = captured.plan.items.map(\.id.storageKey)
                for key in removed { snapshot.removeValue(forKey: key) }
                reply.removed = removed
            }
        } catch {
            reply.error = error.localizedDescription
        }
        send(reply)
    }

    private func report(_ id: Int, progress: SearchResults) {
        send(Response(id: id, progress: progress.finished, total: progress.total, matches: Self.snippets(progress)))
    }

    private static func snippets(_ result: SearchResults) -> [String: String] {
        Dictionary(uniqueKeysWithValues: result.matches.map { ($0.key.storageKey, $0.value) })
    }
}

@main struct SessionDeskHost {
    @MainActor static func main() async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        let server = SessionServer(locations: .current) { reply in
            do {
                var data = try encoder.encode(reply)
                data.append(10)
                try FileHandle.standardOutput.write(contentsOf: data)
            } catch {
                // 父进程关闭管道后，无需再读取请求。
                exit(1)
            }
        }
        let lines = AsyncStream<String> { continuation in
            DispatchQueue.global().async {
                while let line = readLine() { continuation.yield(line) }
                continuation.finish()
            }
        }
        for await line in lines {
            let request = try decoder.decode(Request.self, from: Data(line.utf8))
            await server.receive(request)
        }
    }
}
