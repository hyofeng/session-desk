# Session Desk 架构

应用由 SwiftUI 窗口、会话核心和本地文件读取器组成。客户端无需运行。浏览时读取应用支持的会话文件或数据库，删除时才会调用相应的清理逻辑。界面和应用核心之间传递会话标识，界面无法指定任意待删除路径。

## 从发现到阅读

1. `Locations` 根据主目录、平台和白名单内的进程环境变量确定位置。单元测试传入独立主目录，默认不继承当前用户的路径覆盖。
2. `SessionLibrary` 在 actor 内组织扫描，按客户端隔离读取错误。Codex、Claude 和 Antigravity CLI 由专用目录解析器管理关联关系。其他文件与共享数据库由 `StoreCatalog` 根据 `SessionStore` 识别。
3. `SessionID` 区分来源与原生 ID。新增存储还纳入文件路径的 SHA-256 指纹，分开处理来自不同版本或工作区的相同 ID。Claude Desktop 按元数据挂到 Claude Code 的逻辑记录上，保留原来的收藏和删除身份。
4. `Transcript.read` 解析可见消息。不同客户端有不同的历史规则，包括 Codex 继承片段、Pi 叶节点、Gemini 回退事件、Kimi 分支切换、Hermes 可见性与 OpenCode 混合版本。未知或不完整的数据会产生提示，应用不会推测缺失的消息。
5. `Desk` 在主线程维护当前视图、查询和选中项。`TranscriptIndex` 仅在全文检索时按需加载正文，限制并行读取数量，以文件指纹识别旧缓存。缓存不写入磁盘。

## 删除边界

- 基于当前扫描结果生成 `DeletionPlan`。先拒绝只读或来源不明确的目标，再列出文件、目录、共享索引和数据库 ID。预览阶段不清理会话。
- 确认后重新计算计划，比较范围和文件签名，并检查写入占用。范围或状态发生变化时终止。路径中不允许通过符号链接跳出选定位置。
- Codex 由原生 CLI 删除，计划同时检查线程关系和外部历史引用。Claude 按明确的回退与 BTW 关系清理。Antigravity CLI 核对占用锁并按 ID 同步索引，IDE 有实际数据时保留其副本。
- 文件型清理只处理经过校验的目标。SQLite 更新使用绑定参数，按库执行事务。共享数据库不作为待删除文件。单库事务以外的操作没有跨存储回滚，错误后会停止并刷新列表。
- 新增来源需要注册名称、目录、读取和权限，在临时目录覆盖可见文本、保留项、路径越界和确认期间变化。对删除协议未知的客户端保持只读，并在来源面板说明。

## macOS 与 Windows

已交付的是 macOS 原生应用。`Locations.Platform` 区分 macOS 和 Windows 的应用数据目录，并对 Claude Desktop、Hermes 等关键位置做了路径测试。路径测试不等于 Windows 客户端验收。

下一平台需要接入 Windows 原生窗口、访达与剪贴板的对应服务、进程和文件占用检查、路径与文件身份校验，以及适配的 C/C++ 依赖与打包流程。当前 `Darwin`、`funopen`、`fgetln`、`lsof`、`flock`、`CryptoKit` 和 Apple 框架均属于移植时需核对的平台依赖。在真实 Windows 文件系统验证之前，不启用该平台的写入操作。

## 格式依据

[CC Switch 的应用清单](https://github.com/farion1231/cc-switch/blob/8f0a0e4d067040fb55416babf117e2ee35e5d48c/src-tauri/src/app_config.rs) 提供 19 个应用入口。[会话管理器](https://github.com/farion1231/cc-switch/blob/8f0a0e4d067040fb55416babf117e2ee35e5d48c/src-tauri/src/session_manager/mod.rs) 提供 18 个扫描入口。Session Desk 对照其 [客户端适配器](https://github.com/farion1231/cc-switch/tree/8f0a0e4d067040fb55416babf117e2ee35e5d48c/src-tauri/src/session_manager/providers) 用 Swift 实现本地读取与清理，保留 [MIT 许可声明](Packaging/CC-Switch-LICENSE.txt)。两者不共享配置、登录凭据或应用数据库。
