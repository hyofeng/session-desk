# Session Desk 架构

macOS 和 Windows 分别提供原生桌面界面，共享 Swift 会话核心和本地文件读取器。浏览时读取应用支持的会话文件或数据库，原客户端无需运行。只有确认删除时才会调用相应的清理逻辑。界面和应用核心之间传递会话标识，界面无法指定任意待删除路径。

## 从发现到阅读

1. `Locations` 根据主目录、平台和白名单内的进程环境变量确定位置。单元测试传入独立主目录，默认不继承当前用户的路径覆盖。
2. `SessionLibrary` 在 actor 内组织扫描，按客户端隔离读取错误。Codex、Claude 和 Antigravity CLI 由专用目录解析器管理关联关系。其他文件与共享数据库由 `StoreCatalog` 根据 `SessionStore` 识别。
3. `SessionID` 区分来源与原生 ID。新增存储还纳入文件路径的 SHA-256 指纹，分开处理来自不同版本或工作区的相同 ID。Claude Desktop 按元数据挂到 Claude Code 的逻辑记录上，保留原来的收藏和删除身份。
4. `Transcript.read` 解析可见消息。不同客户端有不同的历史规则，包括 Codex 继承片段、Pi 叶节点、Gemini 回退事件、Kimi 分支切换、Hermes 可见性与 OpenCode 混合版本。未知或不完整的数据会产生提示，应用不会推测缺失的消息。
5. macOS 的 `Desk` 与 Windows 的 `MainWindow` 分别在界面线程维护查询、列表和选中项。`TranscriptIndex` 仅在全文检索时按需加载正文，限制并行读取数量，以文件指纹识别旧缓存。缓存不写入磁盘。

## 删除边界

- 基于当前扫描结果生成 `DeletionPlan`。先拒绝只读或来源不明确的目标，再列出文件、目录、共享索引和数据库 ID。预览阶段不清理会话。
- 确认后重新计算计划，比较范围和文件签名，并检查写入占用。范围或状态发生变化时终止。路径中不允许通过符号链接跳出选定位置。
- Codex 由原生 CLI 删除，计划同时检查线程关系和外部历史引用。Claude 按明确的回退与 BTW 关系清理。Antigravity CLI 核对占用锁并按 ID 同步索引，IDE 有实际数据时保留其副本。
- 文件型清理只处理经过校验的目标。SQLite 更新使用绑定参数，按库执行事务。共享数据库不作为待删除文件。单库事务以外的操作没有跨存储回滚，错误后会停止并刷新列表。
- 新增来源需要注册名称、目录、读取和权限，在临时目录覆盖可见文本、保留项、路径越界和确认期间变化。对删除协议未知的客户端保持只读，并在来源面板说明。

## macOS 与 Windows

macOS 直接由 SwiftUI 调用 `SessionLibrary`。Windows 的 WPF 窗口启动同包的 `engine\SessionDeskHost.exe`。每个窗口对应一个引擎，进程间以 UTF-8 JSON 行通信，不监听端口。引擎持有扫描快照、搜索索引和单次删除计划，客户端仅能请求当前快照中的键。预览票据在刷新、取消、替换计划或使用后失效。关闭窗口时关闭标准输入，子进程随之退出。

两端复用相同的解析器、数据库访问、搜索和删除重检。`Locations.Platform` 确定配置目录。Windows 使用用户配置文件、漫游数据和本地应用数据目录。Windows 的路径参数按 PowerShell 规则引用，恢复命令只允许复制。客户端不会执行来自会话记录的命令或链接。

- `CSessionStream` 使用可复用的行缓冲处理普通和 zstd 日志，跨块拼接超长行，保留换行符和 Codex 的字节边界。
- macOS 通过 `lstat`、`lsof`、`flock` 和 `rename` 检查文件身份、写入占用、会话锁和替换索引。
- Windows 通过 Win32 宽字符 API 处理路径，按卷序列号、文件索引、大小和时间重检。删除前逐级排除重解析点，包括目录联接。占用检查使用共享模式，Antigravity 的已有锁使用 `LockFileEx`，索引通过 `ReplaceFileW` 更新。
- Windows 桌面界面使用 .NET 自包含发布。打包时检查 Swift 引擎导入的 DLL，把 Swift 与 VC 运行库放在引擎旁。

## Windows 集成验证

`Scripts/test-windows.ps1` 将便携包复制到含中文和空格的新目录，运行时只保留系统目录的 `PATH`。`Windows/Smoke` 从隔离配置启动打包后的引擎和应用，检查启动与正常退出。它用实际的 Kimi 和 Copilot 文件格式检查搜索、导出、只读保护、预览过期和删除范围，再驱动 WPF 控件检查收藏、筛选、正文定位和批量取消。测试截图只包含临时样本。

Swift 测试单独由 `Scripts/windows-core.ps1 -Test` 运行，包含真实 Codex CLI、SQLite、占用检测、路径边界和压缩日志。工作流核实执行的测试数量，防止测试发现失败时上传未经验证的程序。

## 格式依据

[CC Switch 的应用清单](https://github.com/farion1231/cc-switch/blob/8f0a0e4d067040fb55416babf117e2ee35e5d48c/src-tauri/src/app_config.rs) 提供 19 个应用入口。[会话管理器](https://github.com/farion1231/cc-switch/blob/8f0a0e4d067040fb55416babf117e2ee35e5d48c/src-tauri/src/session_manager/mod.rs) 提供 18 个扫描入口。Session Desk 对照其 [客户端适配器](https://github.com/farion1231/cc-switch/tree/8f0a0e4d067040fb55416babf117e2ee35e5d48c/src-tauri/src/session_manager/providers) 用 Swift 实现本地读取与清理，保留 [MIT 许可声明](Packaging/CC-Switch-LICENSE.txt)。两者不共享配置、登录凭据或应用数据库。
