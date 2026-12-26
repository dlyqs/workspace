# Workspace

原生 macOS 工作台：标签页与平铺窗口、本地终端、SSH、项目与 Git、Markdown 阅读，以及 AI 账号额度。面向个人 Apple Silicon Mac，只在 macOS 27 上验证过。

## 构建与运行

需要 Swift 6.4 命令行工具（`xcode-select --install`），不需要 Xcode。

```bash
Scripts/build-app.sh
open dist/Workspace.app
```

默认使用临时签名，系统会把每次构建都当成新应用，读取 Claude 与 Cursor 应用的授权随之失效。先运行一次下面的命令，之后重新构建也不必再输密码：

```bash
Scripts/setup-signing.sh
```

它生成一个只用于本机构建的签名证书，放在 `~/Library/Application Support/Workspace Signing`，不加入系统信任，也不改动登录钥匙串。私钥可由当前用户的程序使用，请勿拷贝或提交。已有开发者证书时，可改用 `WORKSPACE_SIGN_IDENTITY` 指定。

应用未公证，只适合在构建它的 Mac 上使用。

## 使用

一个 macOS 窗口里有多个标签页，标签页内平铺的是面板。每个项目面板可以同时显示文件、Git 和终端三个区域。

**从终端看一行源码**　在项目终端双击 Shift，输入 `源码/main.swift:5`，回车。按 ⌥⌘0 回到刚才的终端。想同时看差异和输出，在面板标题栏的“布局”中选“文件 + Git + 终端”。如果没有 Git 仓库，可选“内容 + 终端”。

| 操作 | 方法 |
| --- | --- |
| 打开文件夹 | ⌘O |
| 在项目中找文件 | 双击 Shift、⌥⌘O 或标题栏放大镜。空输入列最近记录，↑↓ 选择，↩ 按底部提示打开，⌘↩ 另开文件标签页，Esc 或 ⌘W 取消 |
| 查项目正文 | ⇧⌘F，支持目录、扩展名、整词和大小写。↑↓ 预览，↩ 定位并保留结果，文件区箭头逐项往返，⇧⌘F 重开列表 |
| 在当前内容中查找 | ⌘F |
| 后退、前进到阅读位置 | ⌘[、⌘]，文件、Markdown 和 Git 差异共用每面板最多 50 个位置 |
| 定位当前文件、切换 Markdown 模式 | ⇧⌘J、⇧⌘M |
| 聚焦终端、文件、Git | ⌥⌘1、⌥⌘2、⌥⌘3。⌥⌘0 返回上一区域 |
| 搜索面板、项目、服务器或账号 | ⌘P。“已打开”直达具体面板，切换到 SSH 面板不会重新连接。输入 `>` 查找可用操作 |
| 返回上一个面板 | ⌥⌘P，可跨当前 macOS 窗口内的标签页 |
| 显示全部标签页 | “显示 → 全部标签”，标签拥挤时也可点下拉按钮 |
| 新建面板、标签页、macOS 窗口 | ⌥⌘N、⌘T、⇧⌘N。新建普通终端用 ⌘N |
| 添加、编辑、删除服务器 | 新建面板或空标签页的打开列表，编辑和删除在服务器旁的“⋯” |
| 切换、关闭标签页 | ⌘1–⌘8，⌘9 为最后一个，⇧⌘W 关闭标签页 |
| 固定区域、将终端作为项目打开、查看告警和恢复操作 | 标题栏“⋯”或“显示 → 面板菜单” |
| 向右、向下分屏 | ⌘D、⇧⌘D。在项目中分屏会新建普通终端。显示原终端用 ⌥⌘1 |
| 移动面板 | 拖标题栏。放到边上为并排，中央为互换，最外缘占整列或整行 |
| 移动面板焦点、放大或还原、关闭面板 | ⌥⌘ 方向键、⇧⌘↩、⌘W |

**查找范围**　始终按当前项目根目录查找，终端中的 `cd` 不改变范围。普通终端需先确认转换，SSH 面板不接管双 Shift。可在“文件”菜单关闭双 Shift。默认跳过依赖和构建目录，可信 Git 项目还跳过忽略项。“包含已忽略”仅对这次查找生效，仍跳过符号链接、非普通文件和 `.git`。正文按单行字面量匹配，读取每个文本文件前 10 MiB 内的完整行，每页 300 处。文件变更后可手动刷新。关闭查找或切换面板会清除正文查询。每个已记录项目最多保存 30 条最近文件的相对路径和行号。

**窄面板与恢复**　固定区域须先取消固定才能组合。内容宽不足 980 pt 时文件和 Git 改为切换，有终端的组合高度不足 480 pt 时只显示输入区域。放宽到 1004 pt、拉高到 504 pt 可恢复原比例。极窄时通过“⋯”切换区域、处理告警或放大。重启恢复布局与路径，运行中的进程不会恢复，SSH 需手动连接。

**体验升级候选版**　使用 [Phase 7 试用与回退清单](docs/acceptance.md#体验升级候选版)。候选版与原版共用数据，先退出旧版并另存 `layout-v2.json` 与 `projects.json`。回退前也要退出并保留新数据副本，旧版再次保存会丢失组合布局字段。真实输入法、旁白、可见延迟和日用效果待用户验证。

在访达中可对 `.md` 文件选择“打开方式 → Workspace”。

首次打开的项目只能浏览。信任项目后才会读取工作树状态和执行 Git 写操作，因为仓库配置可能运行外部程序。

Markdown 只读。远程图片不会加载，原始 HTML 只显示文字，指向项目之外的链接和图片需要确认。

### 账号额度

本机的 ChatGPT（含 Codex）、Claude Code、Claude 应用、Cursor 应用和 Antigravity 登录后，账号会自动出现，无需在网页中登录。应用中换了账号，新账号自动加入，旧账号保留最后一次数据。

首次读取 Claude 和 Cursor 应用时，点“允许”，再在系统提示中输入 Mac 登录密码。之后由本应用记住授权，不再询问。应用从不接触或保存你的登录密码。如果想在换号后仍更新旧账号，在它的“⋯”中选“单独登录以保持更新”（Antigravity 除外）。

Antigravity 的额度经官方命令行读取，需要 1.5.22 或更高版本。可用 `brew upgrade --cask antigravity-cli` 更新。装有 JetBrains IDE 的 Antigravity 插件时，会自动使用它附带的版本。

## 测试与性能

```bash
Scripts/test.sh
```

图标由脚本绘制，修改后重新生成：

```bash
swift Scripts/make-icon.swift Assets/AppIcon.icns
```

性能基线（先执行 `Scripts/build-app.sh`）：

```bash
Packages/WorkspaceKit/.build/release/WorkspaceBench mixed
```

把 `mixed` 换成 `startup`、`tabs`、`reader`、`git`、`memory` 或 `idle` 可测其他场景，不带参数时测终端。`idle` 需要 5 分钟。

## 清理数据

先在应用内逐个移除账号、删除 VPS，这样会一并删除钥匙串条目。然后退出应用，再删除数据目录：

```bash
rm -r ~/Library/Application\ Support/Workspace
```

再删除记住的授权，Claude 和 Cursor 各一条，因此运行两次：

```bash
security delete-generic-password -s app.workspace.safe-storage
```

项目文件和仓库不受影响。

## 文档

- [架构与目录](docs/overview.md)
- [实施计划与进度](docs/workbench-plan.md)
- [体验升级计划](docs/ux-plan.md)
- [多窗口界面改造计划](docs/window-redesign-plan.md)
- [验收清单](docs/acceptance.md)
- 第三方许可证：`dist/Workspace.app/Contents/Resources/ThirdPartyLicenses.txt`
