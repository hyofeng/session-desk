import Foundation

/// 一个客户端入口不一定对应一套存储。Desktop 的本地 Code 记录共享 Claude Code 的 ID。
public enum Provider: String, CaseIterable, Sendable {
    case codex, claude, claudeDesktop = "claude-desktop", agy
    case gemini, grokbuild, opencode, openclaw, hermes, pi, omp
    case mcode, kimi, dsh, copilot, workbuddy, codebuddy, zcode, qoder

    public var name: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        case .agy: "Antigravity"
        case .gemini: "Gemini CLI"
        case .grokbuild: "Grok Build"
        case .opencode: "OpenCode"
        case .openclaw: "OpenClaw"
        case .hermes: "Hermes Agent"
        case .pi: "Pi"
        case .omp: "Oh My Pi"
        case .mcode: "MiniMax Code"
        case .kimi: "Kimi Code"
        case .dsh: "DeepSeek Harness"
        case .copilot: "Copilot CLI"
        case .workbuddy: "WorkBuddy"
        case .codebuddy: "CodeBuddy CLI"
        case .zcode: "ZCode"
        case .qoder: "Qoder CLI"
        }
    }

    public var canDelete: Bool {
        switch self {
        case .mcode, .dsh, .copilot, .workbuddy, .codebuddy, .zcode, .qoder: false
        case .codex, .claude, .claudeDesktop, .agy, .gemini, .grokbuild, .opencode,
             .openclaw, .hermes, .pi, .omp, .kimi: true
        }
    }

    public var managementNote: String {
        switch self {
        case .claudeDesktop: "本机 Code 模式记录按 Desktop 元数据识别，与 Claude Code 去重。"
        case .claude: "项目中的对话文件，另有 Desktop 记录的对话归入 Claude Desktop。"
        case .agy: "CLI 的原生会话可以清理。桌面、IDE 和 ACP 的导出记录由原应用管理。"
        case .qoder: "同时读取国际版和国内版，删除请使用原客户端。"
        case .workbuddy: "同时读取国内版和国际版，删除请使用原客户端。"
        case .opencode, .hermes: "支持文件和 SQLite 存储。共享数据库只清理所选记录。"
        case .kimi: "只显示主代理已提交的历史，删除时同步会话索引。"
        case .pi, .omp: "按会话树的当前分支显示问答。"
        default: canDelete ? "可预览删除范围，确认后清理本机记录。" : "只读。历史与运行状态有关联，删除请使用原客户端。"
        }
    }

    // 仅生成可供检查和复制的命令。绝不将消息、路径或标识符交给 shell 执行。
    func resumeCommand(for session: Session) -> String? {
        func quote(_ text: String) -> String {
            #if os(Windows)
            "'" + text.replacingOccurrences(of: "'", with: "''") + "'"
            #else
            "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
            #endif
        }
        func environment(_ key: String, _ url: URL, command: String) -> String {
            #if os(Windows)
            return "$env:\(key) = \(quote(url.diskPath)); \(command)"
            #else
            return "env \(key)=\(quote(url.diskPath)) \(command)"
            #endif
        }
        let id = session.id.value
        guard id.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9._-]*/) != nil else { return nil }
        guard !session.file.diskPath.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        switch self {
        case .codex: return "codex resume \(id)"
        case .claude, .claudeDesktop: return "claude --resume \(id)"
        case .agy: return session.store == nil ? "agy --conversation \(id)" : nil
        case .gemini: return "gemini --resume \(id)"
        case .grokbuild: return "grok --resume \(id)"
        case .opencode: return "opencode -s \(id)"
        case .pi: return "pi --session " + quote(session.file.diskPath)
        case .omp: return "omp --resume " + quote(session.file.diskPath)
        case .mcode:
            guard let root = session.store?.root else { return nil }
            return environment("MINIMAX_DATA_DIR", root, command: "mcode --session \(id)")
        case .kimi:
            guard let root = session.store?.root else { return nil }
            return environment("KIMI_CODE_HOME", root, command: "kimi --session \(id)")
        case .copilot: return "copilot --resume=\(id)"
        case .codebuddy: return "codebuddy --resume \(id)"
        case .qoder: return (session.edition == "国内版" ? "qoderclicn" : "qodercli") + " --resume \(id)"
        case .openclaw, .hermes, .workbuddy, .dsh, .zcode: return nil
        }
    }
}

struct SessionStore: Hashable, Sendable {
    enum Kind: Sendable { case transcript, database, openCodeFiles, antigravityTranscript }

    let provider: Provider
    let root: URL
    let file: URL
    var kind: Kind = .transcript
    var edition = ""
    var archived = false
    var dependencies = [URL]()
}
