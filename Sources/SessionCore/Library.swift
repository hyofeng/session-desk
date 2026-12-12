import Foundation

public actor SessionLibrary {
    let locations: Locations
    var codexCache = [URL: Rollout]()
    var claudeCache = [URL: ClaudeSummary]()
    var stores = [Provider: [SessionStore: Session]]()

    public init(locations: Locations = .current) {
        self.locations = locations
    }

    public func scan() throws -> LibrarySnapshot {
        var warnings = [String]()
        var sessions = [Session]()
        for provider in Provider.allCases {
            try Task.checkCancellation()
            do {
                switch provider {
                case .codex:
                    let catalog = try CodexCatalog(root: locations.codex, cache: &codexCache)
                    sessions += catalog.sessions
                    warnings += catalog.warnings
                case .claude:
                    let catalog = try ClaudeCatalog(locations: locations, cache: &claudeCache)
                    sessions += catalog.sessions
                    warnings += catalog.warnings
                case .claudeDesktop:
                    // Desktop 是 Claude 目录的一个来源视图，同一份会话只扫描一次。
                    continue
                case .agy:
                    let catalog = try AgyCatalog(root: locations.agy)
                    sessions += catalog.sessions
                    warnings += catalog.warnings
                    var seen = Set(catalog.sessions.map(\.id.value))
                    let other = try additionalSessions(provider)
                    sessions += other.sessions.filter { seen.insert($0.id.value).inserted }
                    warnings += other.warnings
                default:
                    let catalog = try additionalSessions(provider)
                    sessions += catalog.sessions
                    warnings += catalog.warnings
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                warnings.append(provider.name + " · " + error.localizedDescription)
            }
        }
        return LibrarySnapshot(sessions: sessions, warnings: warnings)
    }

    func additionalSessions(_ provider: Provider) throws -> StoreCatalog {
        try StoreCatalog(provider: provider, locations: locations, cache: &stores[provider, default: [:]])
    }

    @concurrent
    public static func read(_ session: Session) async throws -> Transcript {
        try Transcript.read(session)
    }
}
