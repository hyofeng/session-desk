# Session Desk

本地 AI 会话管理器。用一个原生窗口查找不同客户端的对话，阅读问答、收藏、复制恢复命令、导出 Markdown，或在预览后清理本地记录。

**Session Desk for macOS and Windows** is a local session browser for 19 AI coding clients. Search across projects, read conversations, export Markdown and review exactly what a deletion would touch. The interface is in Simplified Chinese. The two native desktop interfaces share the same Swift engine.

- macOS 27 使用 SwiftUI。Windows x64 使用 WPF 与本地会话引擎，两端共用格式解析、检索和删除逻辑。
- 不需要 Session Desk 账号或模型密钥。应用不启动本地 Web 服务，不上传会话，不执行历史消息中的命令。
- 应用直接读取客户端的存储，搜索缓存仅驻留内存。收藏在本机偏好设置中保存标识，不保存消息正文。

## Windows x64

1. 登录 GitHub，打开 [Windows 构建记录](https://github.com/hyofeng/session-desk/actions/workflows/windows.yml)，从成功的运行中下载 `SessionDesk-windows-x64`。构建产物保留 14 天，过期后可以从源码构建。
2. 将压缩包完整解压到独立目录，双击 `SessionDesk.exe`。请保留同级的 `engine` 和 `licenses` 文件夹。便携版包含 Swift 和 .NET 运行库，目前未签名。
3. 应用会读取当前 Windows 用户的本地记录。使用「全部来源」查看各客户端的目录与权限。仅删除 Codex 会话需要另行安装支持 `codex delete --force` 的原生 `codex.exe`。

右键会话可复制 PowerShell 恢复命令或在文件资源管理器中定位源文件。收藏标识保存在 `%LOCALAPPDATA%\SessionDesk\favorites.json`。

![Windows 版 Session Desk 使用测试会话展示来源、会话列表和正文阅读区](docs/images/windows-reader.png)

### 从源码构建 Windows 版

使用 x64 PowerShell 7、Visual Studio 2022 的 C++ 桌面工作负载和 Windows SDK、[Swift 6.4.3](https://www.swift.org/install/windows/)、.NET 10 SDK 及 vcpkg。Swift 6.4.3 内置的 Clang 21 与仅提供 VS 2026 标准库的环境不匹配。以下命令从仓库根目录运行，依赖安装在项目的 `Windows/vcpkg_installed` 中。

```powershell
$env:VCPKG_ROOT = 'C:\vcpkg'
$baseline = (Get-Content Windows/vcpkg.json -Raw | ConvertFrom-Json).'builtin-baseline'
git clone --no-checkout https://github.com/microsoft/vcpkg.git $env:VCPKG_ROOT
git -C $env:VCPKG_ROOT checkout --detach $baseline
& "$env:VCPKG_ROOT\bootstrap-vcpkg.bat" -disableMetrics
./Scripts/build-windows.ps1
```

使用已有 vcpkg 时可跳过克隆，请确保其版本库包含上述基线。输出为 `dist\SessionDesk-windows-x64\`。重复构建前先移走旧的输出目录。

在 Windows x64 上运行完整验证时，先把原生 `codex.exe` 所在目录加入 `PATH`。以下两项测试都使用临时会话。第二项要求已构建便携包。

```powershell
./Scripts/windows-core.ps1 -Test
./Scripts/test-windows.ps1
```

[Windows 工作流](.github/workflows/windows.yml) 可从 Actions 页手动运行。它在 Windows Server 2022 上构建便携包，运行 Swift 集成测试、引擎通信测试和 WPF 窗口测试，全部通过后才上传程序。

## 从源码构建 macOS 版

需要带 macOS 27 SDK 的 Xcode 工具链、Swift 6.2 或更高版本和 Homebrew。命令在仓库根目录执行。

```sh
brew install zstd simdjson libyaml
./Scripts/package.sh
open "dist/Session Desk.app"
```

打包脚本使用本地 ad hoc 签名，没有开发者证书或 Apple 公证。编译时静态链接第三方库。可以将生成的 `Session Desk.app` 移至「应用程序」。浏览已有记录无需安装全部客户端。删除 Codex 会话需安装支持 `codex delete --force` 的本地 Codex CLI。

## 找到并继续一段对话

| 操作 | Windows | macOS |
| --- | --- | --- |
| 查找 / 刷新 | `Ctrl+F` / `Ctrl+R` | `⌘F` / `⌘R` |
| 信息 / 导出 | `Ctrl+I` / `Ctrl+S` | `⌘I` / `⌘S` |
| 多选 | `Ctrl` 或 `Shift` 点选 | `⌘` 或 `⇧` 点选 |
| 预览删除范围 | `Ctrl+Delete` | `⌘⌫` |
| 取消确认 | `Esc` | `Esc` |

1. 从侧栏选来源，再按项目缩小范围。点「全部来源」查看客户端清单、会话数量、存储位置和删除权限。列表只在本地发现记录后才会常驻显示对应来源。
2. 在搜索框查标题、提问摘要、项目、模型、路径或会话 ID。完整 ID 可跨过当前筛选范围定位。Claude 回退前的 ID 也能定位到当前记录。
3. 点工具栏的「全文」查当前范围内的提问和回答。首次搜索按文件加载，分批显示命中结果。阅读区下方可以跳到匹配消息、开头和末尾。
4. 打开「对话信息」查看文件路径和关联会话。支持恢复的来源可以复制命令。请检查命令后在原项目和对应客户端环境中运行，应用不会自动执行。
5. 用星标收藏，或将当前问答导出为 Markdown。Codex 的「显示进度消息」也控制导出是否包含进度。导出文件可能含项目路径、ID 与私密内容。

## 客户端与数据范围

下表的 `~` 指向 macOS 主目录或 Windows 的 `%USERPROFILE%`。Windows 中，Claude Desktop 使用 `%APPDATA%\Claude\claude-code-sessions` 和 `%APPDATA%\Claude-3p\claude-code-sessions`，Hermes 默认使用 `%LOCALAPPDATA%\hermes`。支持浏览的依据是对应客户端已写出可识别的记录，应用不拉取云端历史。「原客户端」表示可以搜索、阅读和导出，删除需要在原软件内操作。

| 客户端 | 默认位置（Windows 差异见上文） | 删除范围 |
| --- | --- | --- |
| Claude Code | `~/.claude/projects/` | 同 ID 副本、回退链、BTW 旁支及附属目录 |
| Claude Desktop | `~/Library/Application Support/Claude/claude-code-sessions/` 和 Claude Code 存储 | 本地 Code 对话与匹配的 Desktop 元数据 |
| Codex | `~/.codex/sessions/`、`archived_sessions/` | 调用原生 CLI，核对派生会话、独立分叉和本地索引 |
| Antigravity | `~/.gemini/antigravity{,-cli,-ide,-acp}/` | CLI 原生会话树、摘要及索引。桌面、IDE、ACP 导出记录只读 |
| Gemini CLI | `~/.gemini/tmp/*/chats/` | 当前记录与经 ID 确认的同名迁移副本 |
| Grok Build | `~/.grok/sessions/`、`archived_sessions/` | 与摘要 ID 匹配的单个会话目录 |
| OpenCode | `~/.local/share/opencode/opencode.db` 和 `storage/` | SQLite v1/v2 指定会话及关联行，或旧版 JSON 文件与片段 |
| OpenClaw | `~/.openclaw/agents/*/sessions/` | 对话文件及所属代理的 `sessions.json` 索引项 |
| Hermes Agent | `~/.hermes/state.db`、`sessions/` | 指定会话与消息行，或独立旧文件 |
| Pi | `~/.pi/agent/sessions/` | 单个会话树文件 |
| Oh My Pi | `~/.omp/agent/sessions/` | 会话文件、同名产物目录和专属备份 |
| Kimi Code | `~/.kimi-code/sessions/` | 会话目录、索引删除记录和更新标记 |
| MiniMax Code | `~/.minimax/v2/sqlite/runtime-state.sqlite` | 原客户端 |
| DeepSeek Harness | `~/.dsh/sessions/` | 原客户端 |
| Copilot CLI | `~/.copilot/session-state/` | 原客户端 |
| WorkBuddy | `~/.workbuddy/projects/`、`~/.workbuddy-ai/projects/` | 原客户端 |
| CodeBuddy CLI | `~/.codebuddy/projects/` | 原客户端 |
| ZCode | `~/.zcode/cli/db/db.sqlite` | 原客户端 |
| Qoder CLI | `~/.qoder/projects/`、`~/.qoder-cn/projects/` | 原客户端 |

Claude Desktop 仅展示能通过 `cliSessionId` 对应的本地 Code 记录，同一会话在总列表中只计算一次。Pi、Oh My Pi 与 Kimi 按当前分支读取，隐藏已撤回的消息。Antigravity 会识别本地导出的对话文本，不尝试还原缺失的正文。工具输出、内部推理和图片二进制不作为聊天正文导出。

应用支持进程环境中的目录覆盖，例如 `CODEX_HOME`、`CLAUDE_CONFIG_DIR`、`PI_CODING_AGENT_DIR`、`PI_CODING_AGENT_SESSION_DIR`、`KIMI_CODE_HOME`、`MINIMAX_DATA_DIR`、`HERMES_HOME`、`COPILOT_HOME`、`DSH_HOME`、`OPENCODE_DB` 和 `XDG_DATA_HOME`。访达启动的应用不一定继承终端的环境。完整规则见 [Locations.swift](Sources/SessionCore/Locations.swift)。

## 清理前请核对

**永久删除不会经过废纸篓或回收站，无法撤销。** 如需保留阅读副本，先导出 Markdown。导出的文字无法恢复原客户端会话状态。

- 选中一条或多条会话后，先查看删除范围，按 `Esc` 可取消。只有点「永久删除」才会执行。多选中有只读会话时整批禁用。
- 确认时重新计算关联范围，检查文件签名、符号链接和写入占用。请正常退出仍在写入目标文件的客户端。
- 共享数据库只处理目标 ID 对应的记录。OpenCode 与 Hermes 同时存在同 ID 新旧记录时，优先显示数据库记录。预览会标明保留的旧文件，删除数据库记录后它们会再次出现。
- 多个文件、数据库和客户端没有统一的跨端事务。操作中断后可能已有部分清理生效，先核对刷新结果。应用不控制其他设备或云端副本。

## 共享核心与 macOS 验证

```sh
swift build
swift test -c release
```

测试以隔离临时目录、SQLite、zstd 和真实 Codex CLI 为基础。macOS 运行完整测试需要 `codex`、`zstd` 和 macOS 自带的 `/usr/sbin/lsof`。没有真实客户端历史时，测试仍能验证格式解析、分支、删除范围和数据库事务。客户端存储格式可能随版本变化，遇到未知格式请提供已脱敏的结构、版本和复现步骤，勿上传完整会话或凭据。

- [SessionCore](Sources/SessionCore) 负责目录解析、会话身份、检索、删除计划和重检。
- [SessionDesk](Sources/SessionDesk) 提供 SwiftUI 窗口、来源目录、阅读器和确认面板。
- [Windows 客户端](Windows/SessionDesk) 通过 [SessionDeskHost](Sources/SessionDeskHost) 的标准输入输出管理会话，无需启动 Web 服务。
- [CSessionStream](Sources/CSessionStream) 用 zstd 解压、simdjson 筛选事件、libyaml 读取 Copilot 工作区。
- [架构和平台边界](ARCHITECTURE.md) 说明客户端接入和平台适配边界。

客户端覆盖范围和格式处理参考 [CC Switch 的会话管理器](https://github.com/farion1231/cc-switch/tree/8f0a0e4d067040fb55416babf117e2ee35e5d48c/src-tauri/src/session_manager)。Session Desk 独立运行，无需安装 CC Switch。第三方许可见 [Packaging](Packaging)。
