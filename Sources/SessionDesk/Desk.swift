import AppKit
import Observation
import SessionCore
import SwiftUI
import UniformTypeIdentifiers

enum SectionChoice: String, CaseIterable {
    case inbox = "全部对话"
    case favorites = "我的收藏"
    case archived = "已归档"
    case related = "关联对话"

    var icon: String {
        switch self {
        case .inbox: "tray.full"
        case .favorites: "star"
        case .archived: "archivebox"
        case .related: "arrow.triangle.branch"
        }
    }
}

enum Ordering: String, CaseIterable {
    case recent = "最近更新"
    case first = "最早更新"
    case size = "文件最大"
    case title = "标题顺序"
}

struct Review: Identifiable {
    let id = UUID()
    let plan: DeletionPlan
}

struct Notice: Identifiable {
    let id = UUID()
    let title: String
    let body: String
}

@Observable
final class Desk {
    let locations: Locations
    private let library: SessionLibrary
    private let searchIndex = TranscriptIndex()
    var snapshot = LibrarySnapshot()
    var section = SectionChoice.inbox
    var source: Provider?
    var project: String?
    var query = ""
    var searchBody = false
    var sort = Ordering.recent
    var selection = Set<SessionID>() {
        didSet {
            if selection != oldValue {
                transcript = nil
                readError = nil
            }
        }
    }
    var transcript: Transcript?
    var readError: String?
    var refreshing = false
    var searching = false
    var scanned = 0
    var searchTotal = 0
    var preparing = false
    var deleting = false
    var review: Review?
    var notice: Notice?
    var feedback: String?
    var snippets = [SessionID: String]()
    var searchFailures = 0
    private(set) var stars = Set(UserDefaults.standard.stringArray(forKey: "starredSessions") ?? [])
    var showProgress = false
    var activeSelection: SessionID? { selection.count == 1 ? selection.first : nil }
    var current: Session? {
        guard let id = activeSelection else { return nil }
        return snapshot.sessions.first { $0.id == id }
    }
    var busy: Bool { preparing || deleting || refreshing }
    var normalizedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var idSearch: Bool {
        guard !searchBody, !normalizedQuery.isEmpty else { return false }
        let query = normalizedQuery
        if query.firstMatch(of: /[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}/) != nil { return true }
        return snapshot.sessions.contains { $0.id.value == query }
    }

    init(locations: Locations = .current) {
        self.locations = locations
        library = SessionLibrary(locations: locations)
    }

    var readOnlySelection: Bool {
        snapshot.sessions.contains { selection.contains($0.id) && !$0.canDelete }
    }

    var activeClients: [Provider] {
        var active = Set(snapshot.sessions.map(\.client))
        if let source { active.insert(source) }
        return Provider.allCases.filter(active.contains)
    }

    func isStarred(_ session: Session) -> Bool { stars.contains(session.id.storageKey) }

    func toggleStar(_ session: Session) {
        let key = session.id.storageKey
        if !stars.insert(key).inserted { stars.remove(key) }
        UserDefaults.standard.set(stars.sorted(), forKey: "starredSessions")
        if section == .favorites { reconcile() }
    }

    func inSection(_ row: Session, _ choice: SectionChoice) -> Bool {
        let related = row.isNested || row.relation == .guardian
        return switch choice {
        case .inbox: !row.archived && !related
        case .favorites: isStarred(row)
        case .archived: row.archived && !related
        case .related: related
        }
    }

    var sectionRows: [Session] { snapshot.sessions.filter { inSection($0, section) } }
    var sourceRows: [Session] { sectionRows.filter { source == nil || $0.client == source } }
    var candidates: [Session] {
        if idSearch { return snapshot.sessions }
        return sourceRows.filter { project == nil || $0.project == project }
    }

    var visible: [Session] {
        let text = normalizedQuery
        var rows = candidates
        if !text.isEmpty {
            if idSearch, rows.contains(where: { $0.id.value == text || $0.aliases.contains(text) }) {
                rows = rows.filter { $0.id.value == text || $0.aliases.contains(text) }
            } else if searchBody {
                rows = rows.filter { snippets[$0.id] != nil }
            } else {
                rows = rows.filter { $0.matches(text) }
            }
        }
        switch sort {
        case .recent: break
        case .first: rows.reverse()
        case .size: rows.sort { $0.byteCount > $1.byteCount }
        case .title: rows.sort { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        }
        return rows
    }

    var heading: String {
        if idSearch { return "按 ID 查找" }
        if let project { return project.isEmpty ? "未标记项目" : (project as NSString).lastPathComponent }
        return source?.name ?? section.rawValue
    }

    func choose(_ choice: SectionChoice) {
        section = choice
        project = nil
        source = nil
        if idSearch { query = "" }
        reconcile(resetMultiple: true)
    }

    func selectSource(_ provider: Provider?) {
        source = provider
        project = nil
        if idSearch { query = "" }
        reconcile(resetMultiple: true)
    }

    func selectProject(_ path: String?) {
        project = path
        if idSearch { query = "" }
        reconcile(resetMultiple: true)
    }

    func reveal(_ id: SessionID) {
        searchBody = false
        query = id.value
        selection = [id]
    }

    func reconcile(resetMultiple: Bool = false) {
        let rows = visible
        let remaining: Set<SessionID> = resetMultiple && selection.count > 1
            ? [] : selection.intersection(rows.map(\.id))
        if remaining.isEmpty, let first = rows.first { selection = [first.id] }
        else if remaining != selection { selection = remaining }
    }

    func refresh() async {
        guard !busy else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let updated = try await library.scan()
            try Task.checkCancellation()
            snapshot = updated
            if let project, !sourceRows.contains(where: { $0.project == project }) { self.project = nil }
            reconcile()
            await searchIndex.removeMissing(in: updated.sessions)
        } catch is CancellationError {
        } catch {
            notice = Notice(title: "读取失败", body: error.localizedDescription)
        }
    }

    func updateSearch() async {
        searching = false
        scanned = 0
        snippets = [:]
        searchFailures = 0
        let text = normalizedQuery
        guard searchBody, !text.isEmpty else { reconcile(resetMultiple: true); return }
        searching = true
        let targets = candidates
        searchTotal = targets.count
        selection = []
        do {
            try await Task.sleep(for: .milliseconds(270))
            let result = try await searchIndex.search(text, in: targets) { [weak self] partial in
                await self?.acceptSearch(partial)
            }
            try Task.checkCancellation()
            acceptSearch(result)
        } catch is CancellationError {
            return
        } catch {
            notice = Notice(title: "搜索失败", body: error.localizedDescription)
        }
        searching = false
    }

    private func acceptSearch(_ result: SearchResults) {
        guard !Task.isCancelled else { return }
        scanned = result.finished
        snippets = result.matches
        searchFailures = result.failedCount
        if selection.isEmpty, !snippets.isEmpty { reconcile() }
    }

    func readCurrent() async {
        readError = nil
        transcript = nil
        guard let current else { return }
        do {
            let detail = try await SessionLibrary.read(current)
            try Task.checkCancellation()
            if activeSelection == current.id { transcript = detail }
        } catch is CancellationError {
        } catch {
            if activeSelection == current.id { readError = error.localizedDescription }
        }
    }

    func previewRemoval(_ ids: Set<SessionID>) async {
        guard !busy, !ids.isEmpty else { return }
        preparing = true
        defer { preparing = false }
        do { review = try await Review(plan: library.prepare(ids)) }
        catch { notice = Notice(title: "无法生成删除预览", body: error.localizedDescription) }
    }

    func confirm(_ plan: DeletionPlan) async {
        guard review?.plan == plan, !busy, plan.blockers.isEmpty else { return }
        deleting = true
        var failure: Notice?
        do {
            try await library.execute(plan)
            stars.subtract(plan.items.map { $0.id.storageKey })
            UserDefaults.standard.set(stars.sorted(), forKey: "starredSessions")
            feedback = "已删除 \(plan.items.count) 条对话及关联记录"
        } catch {
            failure = Notice(title: "删除未完成", body: error.localizedDescription)
        }
        deleting = false
        review = nil
        selection = []
        await refresh()
        if let failure { notice = failure }
    }

    func copy(_ text: String, message: String = "已复制") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        feedback = message
    }

    func export() {
        guard let current, let transcript, !transcript.messages.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        let clean = current.displayTitle.replacingOccurrences(of: "/", with: "／").replacingOccurrences(of: ":", with: "：")
        panel.nameFieldStringValue = String(clean.prefix(54)) + ".md"
        panel.title = "导出当前对话"
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try transcript.markdown(for: current, includeProgress: showProgress).write(to: url, atomically: true, encoding: .utf8)
            feedback = "已导出 Markdown"
        } catch {
            notice = Notice(title: "导出失败", body: error.localizedDescription)
        }
    }
}
