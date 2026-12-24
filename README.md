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

| 操作 | 方法 |
| --- | --- |
| 打开项目、服务器、终端或账号 | 点标签栏末尾的“窗口”（⌥⌘N），在新窗口中选择内容。或 ⌘P 搜索，⌘回车在新标签页打开 |
| 添加、编辑、删除服务器 | 新窗口或新标签页的列表，后两项在服务器的“⋯”中 |
| 新建、关闭标签页 | 标签栏的“＋”或 ⌘T、⇧⌘W |
| 切换标签页 | ⌘1–⌘8，⌘9 为最后一个 |
| 新建终端、macOS 窗口 | ⌘N、⇧⌘N |
| 打开文件夹 | ⌘O |
| 切换项目的终端、文件、Git | ⌥⌘1、⌥⌘2、⌥⌘3，或标题栏 |
| 固定视图、作为项目打开 | 标题栏“⋯” |
| 向右、向下分屏 | ⌘D、⇧⌘D |
| 移动窗口 | 拖标题栏。放到边上为并排，中央为互换，最外缘占整列或整行 |
| 移动焦点 | ⌥⌘ 方向键 |
| 放大或还原、关闭窗口 | ⇧⌘↩、⌘W |
| 切换 Markdown 阅读、源码、并排 | ⇧⌘M，或文件右上角 |
| 在当前内容中查找 | ⌘F |

这里的“窗口”指标签页中平铺的一块，独立的系统窗口称为 macOS 窗口。布局会在重启后还原，服务器需点按后才重新连接。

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
- [多窗口界面改造计划](docs/window-redesign-plan.md)
- [验收清单](docs/acceptance.md)
- 第三方许可证：`dist/Workspace.app/Contents/Resources/ThirdPartyLicenses.txt`
