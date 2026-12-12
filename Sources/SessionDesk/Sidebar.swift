import SessionCore
import SwiftUI

struct ProviderMark: View {
    let provider: Provider
    var size: CGFloat = 19

    private func mark(_ name: String, _ color: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26).fill(color.gradient)
            Image(systemName: name).font(.system(size: size * 0.54, weight: .semibold))
        }
    }

    var body: some View {
        ZStack {
            switch provider {
            case .codex:
                RoundedRectangle(cornerRadius: size * 0.26).fill(.blue.gradient)
                Image(systemName: "chevron.right").font(.system(size: size * 0.55, weight: .bold))
                    .offset(x: -size * 0.12)
                Capsule().frame(width: size * 0.26, height: size * 0.085)
                    .offset(x: size * 0.18, y: size * 0.19)
            case .claude:
                RoundedRectangle(cornerRadius: size * 0.26)
                    .fill(Color(red: 0.84, green: 0.45, blue: 0.31).gradient)
                ForEach(0..<7) { index in
                    Capsule().frame(width: size * 0.082, height: size * 0.73)
                        .rotationEffect(.degrees(Double(index) * 180 / 7 - 5))
                }
            case .agy:
                RoundedRectangle(cornerRadius: size * 0.26)
                    .fill(LinearGradient(colors: [.indigo, .purple, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "mountain.2.fill").font(.system(size: size * 0.52, weight: .semibold))
            case .claudeDesktop: mark("desktopcomputer", .orange)
            case .gemini: mark("sparkle", .blue)
            case .grokbuild: mark("circle.slash", .gray)
            case .opencode: mark("chevron.left.forwardslash.chevron.right", .indigo)
            case .openclaw: mark("pawprint.fill", .red)
            case .hermes: mark("paperplane.fill", .purple)
            case .pi: mark("pi", .teal)
            case .omp: mark("bolt.fill", .mint)
            case .mcode: mark("waveform", .pink)
            case .kimi: mark("moon.stars.fill", .indigo)
            case .dsh: mark("water.waves", .blue)
            case .copilot: mark("eyeglasses", .purple)
            case .workbuddy: mark("briefcase.fill", .orange)
            case .codebuddy: mark("curlybraces", .cyan)
            case .zcode: mark("z.square", .blue)
            case .qoder: mark("q.circle", .teal)
            }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct FilterRow<Icon: View>: View {
    let title: String
    let count: Int
    let active: Bool
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Label {
                    Text(title).lineLimit(1).minimumScaleFactor(0.9).truncationMode(.middle)
                        .fontWeight(active ? .semibold : .regular)
                } icon: { icon() }
                Spacer(minLength: 0)
                if active {
                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.tint)
                }
                Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .selectionDisabled()
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct Project: Identifiable {
    let id: String
    let count: Int
    let name: String
}

struct Sidebar: View {
    let desk: Desk
    @State private var projectFilter = ""
    @State private var showProjectFilter = false
    @State private var showClients = false
    @FocusState private var filteringProjects: Bool

    private var projects: [Project] {
        let groups = Dictionary(grouping: desk.sourceRows, by: \.project)
        var rows = [Project]()
        for (key, sessions) in groups where projectFilter.isEmpty || key.localizedCaseInsensitiveContains(projectFilter) {
            let short = sessions.first?.projectName ?? key
            let duplicate = groups.keys.contains { $0 != key && ($0 as NSString).lastPathComponent == short }
            let title = duplicate ? (key as NSString).abbreviatingWithTildeInPath : short
            rows.append(Project(id: key, count: sessions.count, name: title))
        }
        return rows.sorted { $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count }
    }

    // 资料库只选一项。来源与项目是能同时生效的筛选项，不参与列表的单选。
    private var hasFilter: Bool { desk.project != nil || desk.source != nil || desk.idSearch }

    private var section: Binding<SectionChoice?> {
        Binding(get: { hasFilter ? nil : desk.section }, set: { choice in
            if let choice { desk.choose(choice) }
        })
    }

    var body: some View {
        List(selection: section) {
            ForEach(SectionChoice.allCases, id: \.self) { choice in
                Label(choice.rawValue, systemImage: choice.icon)
                    .fontWeight(hasFilter && desk.section == choice ? .semibold : nil)
                    .tint(choice == .favorites ? .orange : .accentColor)
                    .badge(desk.snapshot.sessions.count { desk.inSection($0, choice) })
                    .tag(choice)
            }
            Section {
                let rows = desk.sectionRows
                ForEach(desk.activeClients, id: \.self) { provider in
                    FilterRow(title: provider.name, count: rows.count { $0.client == provider },
                              active: desk.source == provider) {
                        ProviderMark(provider: provider, size: 18)
                    } action: { desk.selectSource(desk.source == provider ? nil : provider) }
                }
                Button { showClients = true } label: {
                    Label("全部来源（\(Provider.allCases.count)）", systemImage: "square.grid.2x2")
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).selectionDisabled().help("查看会话位置与删除权限")
            } header: {
                HStack {
                    Text("来源")
                    Spacer()
                    if desk.source != nil {
                        Button("全部") { desk.selectSource(nil) }.help("清除来源筛选")
                    }
                }.buttonStyle(.borderless).padding(.trailing, 12)
            }
            Section {
                if showProjectFilter {
                    TextField("项目名称或路径", text: $projectFilter)
                        .textFieldStyle(.roundedBorder)
                        .focused($filteringProjects)
                        .selectionDisabled()
                        .onExitCommand { toggleProjectFilter() }
                }
                ForEach(projects) { project in
                    FilterRow(title: project.name, count: project.count, active: desk.project == project.id) {
                        Image(systemName: "folder")
                    } action: { desk.selectProject(desk.project == project.id ? nil : project.id) }
                        .help(project.id)
                }
            } header: {
                HStack {
                    Text("项目")
                    Spacer()
                    if desk.project != nil {
                        Button("全部") { desk.selectProject(nil) }.help("清除项目筛选")
                    }
                    Button(action: toggleProjectFilter) {
                        Label(showProjectFilter ? "关闭项目筛选" : "筛选项目",
                              systemImage: showProjectFilter ? "xmark.circle.fill" : "magnifyingglass")
                            .labelStyle(.iconOnly)
                    }
                    .help(showProjectFilter ? "关闭项目筛选" : "筛选项目")
                }.buttonStyle(.borderless).padding(.trailing, 12)
            }
        }
        .listStyle(.sidebar)
        .sheet(isPresented: $showClients) { ClientDirectory(desk: desk) }
        .safeAreaBar(edge: .bottom, spacing: 0) { status }
        .navigationSplitViewColumnWidth(min: 194, ideal: 242, max: 320)
    }

    private func toggleProjectFilter() {
        showProjectFilter.toggle()
        projectFilter = ""
        filteringProjects = showProjectFilter
    }

    private var status: some View {
        HStack(spacing: 7) {
            if desk.refreshing {
                ProgressView().controlSize(.small)
                Text("读取本机对话…")
            } else if !desk.snapshot.warnings.isEmpty {
                Button {
                    desk.notice = Notice(title: "部分资料未能读取", body: desk.snapshot.warnings.joined(separator: "\n"))
                } label: {
                    Label("\(desk.snapshot.warnings.count) 项读取提示", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }.buttonStyle(.plain)
            } else {
                Label("本机 · \(desk.snapshot.scannedAt.formatted(date: .omitted, time: .shortened))",
                      systemImage: "internaldrive")
            }
            Spacer()
            Button { Task { await desk.refresh() } } label: {
                Label("刷新对话", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly).frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("r").disabled(desk.busy)
            .help("刷新对话 ⌘R")
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 17).frame(height: 44)
    }
}
