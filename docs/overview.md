# Workspace · macOS 工作台

原生 macOS 工作台。已实现标签页与平铺窗口、本地终端、SSH、项目目录与 Git、Markdown 阅读，以及自动读取本机 ChatGPT、Claude、Cursor 与 Antigravity（Gemini）登录的多账号额度。本文记录架构、运行路径和维护边界。进度、验收和下一步统一见[实施计划](./workbench-plan.md)。多窗口界面的设计与规则见[改造计划](./window-redesign-plan.md)。Workspace 暂用仓库名。

## 运行环境

面向个人 Mac 本地使用，首测 Apple Silicon，暂定 macOS 15+。使用 Swift 6 与 Swift Package Manager，只需命令行工具，不要求安装 Xcode。一个原生 .app，按需启动系统工具和官方客户端。考虑到交互式 shell、项目访问和子进程，首版按本机签名、非 App Sandbox 设计。发布、公证和 App Store 分发另行评估。

```bash
Scripts/build-app.sh   # 生成 dist/Workspace.app，可另给输出目录，例如 dist/preview
Scripts/test.sh        # 构建并运行全部测试
```

直接使用 `swift build` 前先执行 `source Scripts/swiftpm-env.sh`。

| 路径 | 职责 | 维护要点 |
| --- | --- | --- |
| `…/WorkspaceApp/` | 应用入口、菜单、打开列表与 ⌘P、服务器表单、账号与项目面板容器、装配 | 界面状态放在 `@Observable` 模型，不用 `@State`。项目窗口由 `ProjectPanel` 组合三种视图。打开入口只在 `Launcher` 中增改，三处列表共用 |
| `…/WorkspaceCore/` | 标签页与平铺布局、布局文件迁移、子进程、可信程序查找、账号模型、JSON 存储 | 布局变化只在 `WorkspaceLayout` 中完成，规则须与[比对样本](./prototypes/layout-cases.mjs)一致。只共享跨功能约定 |
| `…/WorkbenchKit/` | macOS 窗口、标签栏、平铺与拖放、面板外框、SSH 会话与服务器列表 | 新面板实现 `PanelContent`，窗口只呈现布局，不持有会话。面板始终是 `TileView` 的直接子视图 |
| `…/TerminalKit/` | SwiftTerm 视图、PTY、进程回收 | `TerminalGuardian` 拦截剪贴板与链接，升级 SwiftTerm 后须重跑测试 |
| `…/SSHKit/`、`…/SSHAskPass/` | 连接参数、钥匙串、提示分类、一次性应答 | 主机核对与密码提示分开处理，只有完全匹配的提示可自动填充 |
| `…/GitKit/` | Git 命令、状态、日志、差异、提交、同步、合并与变基 | 不含界面。写操作必须经过 `exclusively`，写入前核对用户看到的状态 |
| `…/ProjectKit/` | 项目会话、项目窗口模型、文件视图、Git 视图、分支菜单、差异与冲突界面 | 写操作只经 `ProjectSession.perform`，确认框统一用 `OperationPrompt` |
| `…/ReaderKit/` | Markdown 解析、原生排版、本地图片、链接去向 | 只用迭代遍历语法树，防止恶意嵌套耗尽栈。升级 swift-cmark 后重跑 `ReaderTests` |
| `…/AccountsKit/` | 本机登录的自动发现、单独登录、刷新调度、SQLite 历史、排序和总览界面 | 读取本机登录实现 `LocalAccountSource`，单独登录实现 `AccountProvider`。界面按行观察，避免整表重绘 |
| `…/ProviderOpenAI/` | Codex app-server 协议、`~/.codex` 默认登录、单独登录 | 先核对配置目录与身份，再更新该账号。不得改动默认目录的权限或内容 |
| `…/ProviderClaude/` | Claude Code 账号命令与 `get_usage` 控制请求、Claude 应用的登录 | 两处登录相互独立，可能是不同账号。前者接口为实验性，升级客户端后重跑 `ClaudeTests`，禁止发送用户消息。后者的缓存格式和接口均未公开 |
| `…/ProviderCursor/` | Cursor 应用的登录，以及官方 Grok Build CLI 的单独登录 | 单独登录时 `HOME` 与 `GROK_HOME` 都要隔离，登录存于文件，添加前须告知用户。应用接口未公开 |
| `…/ProviderAntigravity/` | Antigravity 官方命令行的登录状态与 `usage --json` | 条款禁止第三方软件直接使用其令牌，只能走官方命令行。需 1.5.22 以上，先查版本与登录状态，再查额度 |
| `…/WorkspaceBench/` | 无界面性能基线，场景见[说明](../README.md#测试与性能) | 不含屏幕呈现。改动性能相关代码后重测对应场景 |
| `Packages/WorkspaceKit/Tests/` | 无界面测试、合成数据、本机 SSH 端点 | 禁止放入真实登录态、终端记录、私有代码或 VPS 信息 |
| `Assets/AppIcon.icns` | 应用图标，由 `Scripts/make-icon.swift` 生成 | 改图形只改脚本，再重新生成 |
| Gemini | 未接通 | 见[实施计划](./workbench-plan.md) |

上表的 `…/` 代表 `Packages/WorkspaceKit/Sources/`。外部依赖只给使用它的目标引入，锁定通过验证的版本。

## 关键数据流

- **窗口** — 每个 macOS 窗口有若干标签页，每个标签页有自己的分屏树、焦点和放大状态。面板可跨标签页和 macOS 窗口移动。会话按稳定 ID 管理，移动、切换视图或标签页都不重启进程。内容首次显示时才创建，隐藏时保持原尺寸且不重绘。重启只恢复布局和路径，远程连接由用户点击恢复。
- **终端** — 键盘与 PTY 双向传输，后台处理 I/O，遵循终端库的线程约束合并屏幕更新。高速输出时施加背压，限制回滚缓存，避免丢弃控制序列。SSH 通过系统客户端校验主机后才可请求对应密钥串条目。
- **项目** — 每个项目窗口有自己的视图、文件和选中状态，同一目录的窗口共用一份会话。菜单命令作用于当前焦点窗口。文件事件和 Git 命令完成事件合并刷新。未受信任的项目不读取工作树状态，也不执行仓库配置中的程序。写操作前重新检查 HEAD 和索引，写后按仓库实际状态刷新。
- **Markdown** — 后台读取并解析，按段送到主线程。源码与阅读视图共用一个以源码行表示的位置，只有用户滚动或跳转才会改变它。文件内容不可信：不执行 HTML，不加载远程资源，越出项目的目标须用户确认。
- **账号** — 应用运行时比较几个本地文件，发现本机客户端登录、退出或换号，只在有变化时读取额度，按身份归入已有账号或自动新增。面板可见时每 5 秒检查一次，其余时间每分钟一次。换号后旧账号保留最后一次数据。也可单独登录，此时创建独立配置，本机换号后仍能刷新。手动刷新、定时刷新和唤醒共用任务队列，同账号只发一次请求。共享额度按服务、账号、工作区、额度池和周期去重。过期保留上次成功时间，明确标记陈旧。

## 数据与诊断

`~/Library/Application Support/Workspace/` 保存带版本的布局（`layout-v2.json`，旧版 `layout.json` 只读取一次，不改动）、服务器配置、账号索引和最近项目（路径、信任与展开状态），仅当前用户可读。账号索引只含别名、脱敏邮箱、团队名称和加盐摘要。`accounts.sqlite` 保存最新额度和 90 天内的变化，解绑时删除对应内容。`Accounts/<账号 ID>/` 是各官方客户端的独立配置目录，删除前应先在应用内解绑，否则钥匙串条目会残留。`Runtime/grok/` 是 Grok Build CLI 解包的程序文件，可随时删除。SSH 密码放系统 Keychain，AI 登录材料由各官方渠道管理。本机登录只读：ChatGPT、Claude Code 与 Antigravity 经官方客户端读取，不接触令牌，Claude 与 Cursor 应用的令牌在用户同意钥匙串授权后解密，只留在内存中，只发往各自的官方接口，不续期也不保存。解密密钥记入本应用自己的钥匙串条目 `app.workspace.safe-storage`，只有同一签名的应用能读，因此固定签名后只需授权一次。后台读取从不弹出授权。不收集浏览器 Cookie，不记录命令、文件正文、账号明文或授权响应。不引入常驻服务器、后台守护或遥测。

默认用 Swift Testing、独立测试进程、临时 bare 仓库和受控 PTY 验证。使用 OSLog 和 signpost 记录耗时、计数及脱敏错误。遵守用户约束，助手不启动图形界面，不运行 Playwright、界面自动化或 Computer Use。真实登录、界面对照及可见性能由用户在本机完成，证据要求见计划。
