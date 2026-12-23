# Workspace

原生 macOS 工作台：多窗分屏、本地终端、SSH、项目与 Git、Markdown 阅读，以及 AI 账号额度。面向个人 Apple Silicon Mac，只在 macOS 27 上验证过。

## 构建与运行

需要 Swift 6.4 命令行工具（`xcode-select --install`），不需要 Xcode。

```bash
Scripts/build-app.sh
open dist/Workspace.app
```

构建脚本默认使用临时签名，每次重新构建后钥匙串可能再次询问授权。固定签名身份可避免：

```bash
WORKSPACE_SIGN_IDENTITY="Apple Development: ..." Scripts/build-app.sh
```

应用未公证，只适合在构建它的 Mac 上使用。

## 使用

| 操作 | 方法 |
| --- | --- |
| 新建终端、窗口 | ⌘T、⌘N |
| 向右、向下分屏 | ⌘D、⇧⌘D |
| 切换侧栏页：工作台、项目、提交 | ⌘1、⌘2、⌘3 |
| 打开文件夹、Git 日志 | ⌘O、⌘9 |
| 切换 Markdown 阅读、源码、并排 | ⇧⌘M，或面板右上角 |
| 在当前内容中查找 | ⌘F |
| 连接 VPS | 工作台侧栏添加后点按 |
| 查看账号额度 | 工作台侧栏打开“账号” |

在访达中可对 `.md` 文件选择“打开方式 → Workspace”。

首次打开的项目只能浏览。信任项目后才会读取工作树状态和执行 Git 写操作，因为仓库配置可能运行外部程序。

Markdown 只读。远程图片不会加载，原始 HTML 只显示文字，指向项目之外的链接和图片需要确认。

## 测试与性能

```bash
Scripts/test.sh
```

性能基线（先执行 `Scripts/build-app.sh`）：

```bash
Packages/WorkspaceKit/.build/release/WorkspaceBench mixed
```

把 `mixed` 换成 `startup`、`reader`、`git`、`memory` 或 `idle` 可测其他场景，不带参数时测终端。`idle` 需要 5 分钟。

## 清理数据

先在应用内逐个解绑账号、删除 VPS，这样会一并删除钥匙串条目。然后退出应用，再删除数据目录：

```bash
rm -r ~/Library/Application\ Support/Workspace
```

项目文件和仓库不受影响。

## 文档

- [架构与目录](docs/overview.md)
- [实施计划与进度](docs/workbench-plan.md)
- [验收清单](docs/acceptance.md)
- 第三方许可证：`dist/Workspace.app/Contents/Resources/ThirdPartyLicenses.txt`
