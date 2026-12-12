import Foundation

/// 数据目录与磁盘记录的解析分开。测试用的 home 不继承运行进程的覆盖路径。
public struct Locations: Sendable {
    public enum Platform: Sendable {
        case macOS, windows

        public static var current: Self {
            #if os(Windows)
            .windows
            #else
            .macOS
            #endif
        }
    }
    public let home: URL
    public let codex: URL
    private let platform: Platform
    private let overrides: [String: String]

    public init(home: URL, codexHome: URL? = nil, platform: Platform = .current, environment: [String: String] = [:]) {
        let base = Self.physicalRoot(home)
        self.home = base
        self.platform = platform
        overrides = environment.filter { Self.supportedKeys.contains($0.key) && !$0.value.trimmed.isEmpty }
        let specified = overrides["CODEX_HOME"].flatMap { Self.absolute($0, home: base) }
        codex = (codexHome ?? specified).map(Self.physicalRoot) ?? self.home.appending(path: ".codex")
    }

    private static let supportedKeys: Set<String> = [
        "CODEX_HOME", "CLAUDE_CONFIG_DIR", "PI_CODING_AGENT_DIR", "PI_CODING_AGENT_SESSION_DIR",
        "PI_PROFILE", "OMP_PROFILE", "PI_CONFIG_DIR", "KIMI_CODE_HOME", "DSH_HOME", "MINIMAX_DATA_DIR", "MAVIS_DATA_DIR",
        "COPILOT_HOME", "WORKBUDDY_CONFIG_DIR", "WORKBUDDY_AI_CONFIG_DIR", "CODEBUDDY_CONFIG_DIR",
        "QODER_CONFIG_DIR", "QODERCN_CONFIG_DIR", "HERMES_HOME", "XDG_DATA_HOME", "OPENCODE_DB",
        "LOCALAPPDATA", "APPDATA", "T3CODE_HOME",
    ]

    public static var current: Self {
        let environment = ProcessInfo.processInfo.environment
        #if os(Windows)
        if let profile = environment["USERPROFILE"], !profile.isEmpty {
            return Self(home: URL(filePath: profile, directoryHint: .isDirectory), environment: environment)
        }
        #endif
        return Self(home: FileManager.default.homeDirectoryForCurrentUser, environment: environment)
    }

    private static func physicalRoot(_ url: URL) -> URL {
        #if os(Windows)
        return url.standardizedFileURL
        #else
        if let path = try? url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        return url
        #endif
    }

    private static func absolute(_ string: String, home: URL) -> URL? {
        if string.hasPrefix("~/") { return home.appending(path: String(string.dropFirst(2))) }
        #if os(Windows)
        if string.hasPrefix("~\\") { return home.appending(path: String(string.dropFirst(2))) }
        guard string.firstMatch(of: /^[A-Za-z]:[\\\/]/) != nil else { return nil }
        #else
        guard (string as NSString).isAbsolutePath else { return nil }
        #endif
        return URL(filePath: string)
    }

    private func override(_ key: String) -> URL? {
        overrides[key].flatMap { Self.absolute($0, home: home) }.map(Self.physicalRoot)
    }

    private var appData: URL {
        switch platform {
        case .macOS: home.appending(path: "Library/Application Support")
        case .windows: override("APPDATA") ?? home.appending(path: "AppData/Roaming")
        }
    }

    var claude: URL { (override("CLAUDE_CONFIG_DIR") ?? home.appending(path: ".claude")).appending(path: "projects") }
    var desktop: URL { appData.appending(path: "Claude/claude-code-sessions") }
    var desktopRoots: [URL] { [desktop, appData.appending(path: "Claude-3p/claude-code-sessions")] }
    var agy: URL { home.appending(path: ".gemini/antigravity-cli") }
    var ide: URL { home.appending(path: ".gemini/antigravity") }
    var antigravityRoots: [URL] {
        [agy, ide, home.appending(path: ".gemini/antigravity-ide"), home.appending(path: ".gemini/antigravity-acp")]
    }

    func antigravityTranscripts() throws -> [(URL, String)] {
        var sources = [(URL, String)]()
        for slots in [appData.appending(path: "orca/agy-sessions"), home.appending(path: ".gemini/sessions")] {
            for dir in try directories(slots) where dir.lastPathComponent.wholeMatch(of: /[0-9a-fA-F]{32}/) != nil {
                sources.append((dir, "Orca"))
            }
        }
        sources += zip(antigravityRoots, ["CLI", "桌面版", "IDE", "ACP"])
        for profile in try directories(home.appending(path: ".cc-switch/agy")) {
            sources.append((profile.appending(path: "antigravity-cli"), "独立配置"))
        }
        for base in [override("T3CODE_HOME"), home.appending(path: ".t3")].compactMap({ $0 }) {
            for state in ["userdata", "dev"] {
                for dir in try directories(base.appending(path: state + "/providers/antigravity")) {
                    sources.append((dir.appending(path: "antigravity-acp"), "T3 Code"))
                }
            }
        }
        return sources
    }
    var hermes: URL {
        if let dir = override("HERMES_HOME") { return dir }
        switch platform {
        case .macOS: return home.appending(path: ".hermes")
        case .windows: return (override("LOCALAPPDATA") ?? home.appending(path: "AppData/Local")).appending(path: "hermes")
        }
    }
    var openCode: URL { (override("XDG_DATA_HOME") ?? home.appending(path: ".local/share")).appending(path: "opencode") }
    var openCodeDB: URL {
        if let db = override("OPENCODE_DB") { return db }
        return openCode.appending(path: overrides["OPENCODE_DB"] ?? "opencode.db")
    }
    var mcode: URL { override("MINIMAX_DATA_DIR") ?? override("MAVIS_DATA_DIR") ?? home.appending(path: ".minimax") }
    var kimi: URL { override("KIMI_CODE_HOME") ?? home.appending(path: ".kimi-code") }
    var grok: URL { home.appending(path: ".grok") }
    var piAgent: URL { override("PI_CODING_AGENT_DIR") ?? home.appending(path: ".pi/agent") }

    func piRoot(_ provider: Provider) throws -> (url: URL, flat: Bool) {
        var path = overrides["PI_CODING_AGENT_SESSION_DIR"]
        if provider == .pi, path == nil {
            let settings = piAgent.appending(path: "settings.json")
            if try FileStamp.read(settings) != nil {
                _ = try FileStamp.file(settings)
                path = try jsonObject(Data(contentsOf: settings))["sessionDir"] as? String
            }
        }
        if let path, !path.isEmpty {
            guard let url = Self.absolute(path, home: home), url.path != "/", url.path != home.path else {
                throw LibraryError("需要明确的绝对会话目录，不能使用相对路径或主目录")
            }
            return (Self.physicalRoot(url), true)
        }
        if provider == .pi { return (piAgent.appending(path: "sessions"), false) }
        let profile = overrides["OMP_PROFILE"] ?? overrides["PI_PROFILE"] ?? "default"
        guard profile.wholeMatch(of: /[a-z0-9][a-z0-9._-]{0,63}/) != nil, !profile.hasSuffix(".") else {
            throw LibraryError("Oh My Pi 档案名称无效")
        }
        let suffix = profile == "default" ? "" : "/profiles/" + profile
        if profile == "default", let agent = override("PI_CODING_AGENT_DIR") {
            return (agent.appending(path: "sessions"), false)
        }
        if let xdg = override("XDG_DATA_HOME"), platform != .windows {
            let data = xdg.appending(path: "omp" + suffix)
            if try FileStamp.read(data)?.directory == true { return (data.appending(path: "sessions"), false) }
        }
        let directory = overrides["PI_CONFIG_DIR"] ?? ".omp"
        guard !directory.split(separator: "/").contains("..") else { throw LibraryError("Oh My Pi 目录无效") }
        let root = home.appending(path: directory.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        return (root.appending(path: String(suffix.dropFirst()) + (suffix.isEmpty ? "" : "/") + "agent/sessions"), false)
    }

    func buddyRoots(_ provider: Provider) -> [(URL, String)] {
        switch provider {
        case .qoder:
            return [((override("QODER_CONFIG_DIR") ?? home.appending(path: ".qoder")), "国际版"),
                    ((override("QODERCN_CONFIG_DIR") ?? home.appending(path: ".qoder-cn")), "国内版")]
        case .workbuddy:
            let configured = override("WORKBUDDY_CONFIG_DIR")
            let international = configured?.lastPathComponent == ".workbuddy-ai"
            return [((international ? nil : configured) ?? home.appending(path: ".workbuddy"), "国内版"),
                    (override("WORKBUDDY_AI_CONFIG_DIR") ?? (international ? configured : nil) ?? home.appending(path: ".workbuddy-ai"), "国际版")]
        case .codebuddy: return [(override("CODEBUDDY_CONFIG_DIR") ?? home.appending(path: ".codebuddy"), "")]
        default: return []
        }
    }

    public func paths(for app: Provider) throws -> [URL] {
        switch app {
        case .codex: [codex.appending(path: "sessions"), codex.appending(path: "archived_sessions")]
        case .claude: [claude]
        case .claudeDesktop: desktopRoots + [claude]
        case .agy: antigravityRoots
        case .gemini: [home.appending(path: ".gemini/tmp")]
        case .grokbuild: [grok.appending(path: "sessions"), grok.appending(path: "archived_sessions")]
        case .opencode: [openCodeDB, openCode.appending(path: "storage")]
        case .openclaw: [home.appending(path: ".openclaw/agents")]
        case .hermes: [hermes.appending(path: "state.db"), hermes.appending(path: "sessions")]
        case .pi, .omp: [try piRoot(app).url]
        case .kimi: [kimi.appending(path: "sessions")]
        case .dsh: [(override("DSH_HOME") ?? home.appending(path: ".dsh")).appending(path: "sessions")]
        case .mcode: [mcode.appending(path: "v2/sqlite/runtime-state.sqlite")]
        case .copilot: [(override("COPILOT_HOME") ?? home.appending(path: ".copilot")).appending(path: "session-state")]
        case .zcode: [home.appending(path: ".zcode/cli/db/db.sqlite")]
        case .workbuddy, .qoder, .codebuddy: buddyRoots(app).map { $0.0.appending(path: "projects") }
        }
    }
}
