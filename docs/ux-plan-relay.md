# Workspace 体验升级交接

[唯一阶段主表与授权](./ux-plan.md#阶段主表) · 计划 /Users/roderick/gitlocal/dlyqs/workspace/docs/ux-plan.md
工作流 /Users/roderick/gitlocal/dlyqs/dev-workflow-skill/SKILL.md
高效执行 /Users/roderick/gitlocal/dlyqs/dev-workflow-skill/references/efficient-execution.md
会话接力 /Users/roderick/gitlocal/dlyqs/dev-workflow-skill/references/conversation-relay.md

- 工作区 /Users/roderick/gitlocal/dlyqs/workspace，local，项目 767f2b11-0299-4da4-b7b9-bd153b56c39e，main，HEAD ab93c6c3b9605adc34eacf21b581b9468d4ed14e。
- 批次 B1 固定 Phase 1，涉及事件、文件系统、查看器和五万路径性能，独立验收后再改组合布局。B1 前任 01a2b19e-6f14-7210-99ae-d787f8e7b35a 已退出写入。
- 批次 B2 固定 Phase 2、3，前任 01a2b1b2-5faa-70d2-9c5f-b4e70332603b 已完成本批交付并退出写入。
- 批次 B3 固定 Phase 4，前任 01a2b1ca-52ea-7491-98b9-8c75042acea7 已完成本批交付并退出写入。
- 批次 B4 固定 Phase 5，前任 01a2b1dc-d735-7f01-8b47-a4e8a79ab470 已完成本批交付并退出写入。
- 批次 B5 固定 Phase 6，前任 01a2b1eb-d6e8-76d0-b9dd-dcf24da44999 已完成本批交付并退出写入。
- 批次 B6 固定 Phase 7、8，executing，令牌 `UX-B5-B6-A364BD0E-CFE4-4643-9882-0EF5F095C13B`，当前唯一写入者 01a2b1fb-8485-73d0-89a7-2f88ba26a8cc（local），收到正式启动后复核清单、代码摘要和验证证据，已登记 accepted。已验证 Phase 7 交付，验收反馈须对应同一构建。当前仍在 B6 范围内，不另建后继。
- 用户原话“请高效完成该计划”。auto，全部剩余阶段，同目录串行，无并行工作树，不提交、不发布、不覆盖正式版和用户数据。不启动图形应用、不使用 UI 自动化。真机反馈仅最终验收必需。
- 初始未跟踪 docs/ux-plan.md 与 docs/ux-review/ 下 index.html、palette-light.png、git-narrow-list-light.png、tabs-narrow-dark.png。无已跟踪改动。排除计划、交接和日志后初始摘要 bb4ded3b1bd0e186612901d5a0fd07003ac9afbf84bba452e387973de8936f7d。
- 摘要在根目录执行 `{ git diff HEAD --binary; git ls-files -o --exclude-standard -- Packages Scripts docs/ux-review | xargs shasum -a 256; } | shasum -a 256`。
- B1 实际代码摘要 `69cc1c184c699580ee10862508b0673e5059afecc3e7b0e27f8f6b2026d66cb8`，同上命令。B2 实际代码摘要 `96553e7567b8b756b64c9fd317067fe9f85a62c07757a2d3909dc4836381633f`。B3 实际代码摘要 `7c6d27594f4c02f52aa7dc566d448d38320c7f6a550fe5ca3f580bfa2892a169`。B4 实际代码摘要 `5485f52f4b3d7cc065d030cfb9e022227b8dec8b7bfea3259f30c6cc78bf3fbd`。B5 实际代码摘要 `7f91c3979c252b0dcb6060da1250074805841fb7325351bacaa72d65969cdf18`。B6 工程交付摘要 `4752aa184dc995e811715d3141b02724515be20b8e79d8f75eb452573d92206a`。未提交，无并行执行者，无待回收的工作树。以下为 B6 工程交付时的改动，包括前序未提交输入。

```text
 M Packages/WorkspaceKit/Sources/AccountsKit/AccountCard.swift
 M Packages/WorkspaceKit/Sources/AccountsKit/AccountText.swift
 M Packages/WorkspaceKit/Sources/AccountsKit/AccountsView.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/CodeView.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/MarkdownPane.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/PanelViews.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/ProjectLibrary.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/ProjectSession.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/ProjectViews.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/ProjectWindowModel.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/TreeAndCommitViews.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/Viewers.swift
 M Packages/WorkspaceKit/Sources/TerminalKit/TerminalProcesses.swift
 M Packages/WorkspaceKit/Sources/TerminalKit/TerminalSession.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/PanelContent.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/PanelHeader.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/PanelView.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/SSHPanel.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/TabBar.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/TerminalPanel.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/TileView.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/WorkbenchController.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/WorkbenchWindow.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/AppDelegate.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/LaunchTimeline.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/MainMenu.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/OpenList.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/OpenListViews.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/ProjectPanels.swift
 M Packages/WorkspaceKit/Sources/WorkspaceBench/MixedBench.swift
 M Packages/WorkspaceKit/Sources/WorkspaceCore/Layout.swift
 M Packages/WorkspaceKit/Sources/WorkspaceCore/WorkspaceLayout.swift
 M Packages/WorkspaceKit/Tests/AccountsTests/AccountsTests.swift
 M Packages/WorkspaceKit/Tests/AccountsTests/LocalAccountTests.swift
 M Packages/WorkspaceKit/Tests/CoreTests/LayoutTests.swift
 M Packages/WorkspaceKit/Tests/ProjectTests/MarkdownTests.swift
 M Packages/WorkspaceKit/Tests/ProjectTests/OpenListTests.swift
 M Packages/WorkspaceKit/Tests/ProjectTests/ProjectTests.swift
 M Packages/WorkspaceKit/Tests/ProjectTests/WindowTests.swift
 M Packages/WorkspaceKit/Tests/TerminalTests/TerminalTests.swift
 M Packages/WorkspaceKit/Tests/TerminalTests/WorkbenchTests.swift
 M README.md
 M docs/acceptance.md
 M docs/overview.md
?? Packages/WorkspaceKit/Sources/ProjectKit/FilePath.swift
?? Packages/WorkspaceKit/Sources/ProjectKit/FileSearch.swift
?? Packages/WorkspaceKit/Sources/ProjectKit/ProjectFiles.swift
?? Packages/WorkspaceKit/Sources/ProjectKit/ReadingHistory.swift
?? Packages/WorkspaceKit/Sources/ProjectKit/TextMatches.swift
?? Packages/WorkspaceKit/Sources/ProjectKit/TextSearch.swift
?? Packages/WorkspaceKit/Sources/WorkspaceApp/FilePalette.swift
?? Packages/WorkspaceKit/Sources/WorkspaceApp/PanelNavigation.swift
?? Packages/WorkspaceKit/Sources/WorkspaceApp/ProjectRegions.swift
?? Packages/WorkspaceKit/Sources/WorkspaceApp/TextResults.swift
?? Packages/WorkspaceKit/Tests/ProjectTests/FileSearchTests.swift
?? Packages/WorkspaceKit/Tests/ProjectTests/PanelBenchmark.swift
?? Packages/WorkspaceKit/Tests/ProjectTests/PanelNavigationTests.swift
?? Packages/WorkspaceKit/Tests/ProjectTests/ReadingHistoryTests.swift
?? Packages/WorkspaceKit/Tests/ProjectTests/RegionTests.swift
?? Packages/WorkspaceKit/Tests/ProjectTests/TextSearchTests.swift
?? Scripts/check-layout-v2.sh
?? docs/ux-plan-relay.md
?? docs/ux-plan.md
?? docs/ux-review/git-narrow-list-light.png
?? docs/ux-review/index.html
?? docs/ux-review/palette-light.png
?? docs/ux-review/phase3-1100-dark.png
?? docs/ux-review/phase3-1100-light.png
?? docs/ux-review/phase3-1440-dark.png
?? docs/ux-review/phase3-1440-light.png
?? docs/ux-review/phase3-420-dark.png
?? docs/ux-review/phase3-420-light.png
?? docs/ux-review/phase5-all.png
?? docs/ux-review/phase5-opened.png
?? docs/ux-review/phase5-tabs-1100.png
?? docs/ux-review/phase5-tabs-640.png
?? docs/ux-review/phase6-hit.png
?? docs/ux-review/phase6-results.png
?? docs/ux-review/phase7-benchmarks.md
?? docs/ux-review/tabs-narrow-dark.png
```

## 交付与恢复

- [Phase 1 证据](./ux-plan.md#phase-1) 与 [架构](./overview.md#关键数据流)。`Scripts/test.sh ProjectTests TerminalTests CoreTests ReaderTests` 及独立 Release 五万文件 30 组均通过。日志在本机 `.build/ux-four.log`、`.build/ux-search-release.log`，完整复测命令在计划内。保留未启用的钥匙串实测，Phase 7 留意进程内存回落。仅 Phase 8 的人工反馈为最终验收必需。
- B2 [Phase 2](./ux-plan.md#phase-2)、[Phase 3](./ux-plan.md#phase-3)。新增 `ProjectRegions`，外层仍只有一个面板，区域切换顺序与历史位置分开。列表宽度与开关各自维护。保留 `FileOpening` 打开前后身份复核、固定视图路由、SwiftTerm 完整修饰键。修复快速重开终端时旧会话误清理，回归见 `.build/ux-b2-phase2-retest.log`。
- 五组 `Scripts/test.sh CoreTests ProjectTests TerminalTests GitTests ReaderTests`、追加本地 SSHTests、`Scripts/check-layout-v2.sh` 双向互读、旧原型 21 项均通过。真实 PTY 100 轮、三处联动 30 轮和宽窄深浅色见 `Tests/ProjectTests/{WindowTests,RegionTests}.swift` 与 `docs/ux-review/phase3-*.png`。未启用钥匙串与 Python 密码端点。日志 `.build/ux-b2-{phase3,ssh,regions,compatibility,prototypes}.log`。
- 试用包 `dist/ux-phase-3/Workspace.app` 0.1.0 (1) arm64，Workspace Local Signing，严格签名通过。原包未改，试用前退出旧版并备份布局和项目记录。没有启动图形应用，不操作现有 Workspace。构建、测试均已结束，不需重启服务。Phase 7 使用新的 dist 子目录，禁止覆盖旧产物。
- B3 [Phase 4](./ux-plan.md#phase-4)。`ProjectWindowModel` 各自保留最多 50 个 `ReadingHistory` 位置。目录临时预览、项目最近文件、⌥⌘0 区域切换及 ⌘[ / ⌘] 位置历史分开。B4 列出后台面板时读取已确认的文件与当前区域，避免创建查看器、终端或连接。已显示的 Git 差异跳转只用核验过的工作树新行，历史提交只定位当前文件。
- `Tests/ProjectTests/ReadingHistoryTests.swift` 六项及菜单快捷键、原 PTY 100 轮、三处联动 30 轮通过。见 `.build/ux-b3-context-menu.log` 和 `.build/ux-b3-retest.log`。 `Scripts/test.sh ProjectTests GitTests ReaderTests TerminalTests CoreTests`、`Scripts/check-layout-v2.sh`、旧原型 21 项和 `git diff --check HEAD` 通过。常规测试未启用真实钥匙串及独立五万文件基准。B3 五组合跑曾有一次仓库恢复用例超时，详见 Phase 3 回归复核。已在 ProjectSession 合并并串行识别仓库，保留同根事件流。未重新出包，现有试用包仅含 Phase 1–3。
- B4 [Phase 5](./ux-plan.md#phase-5)。`PanelNavigation.swift` 按面板 ID 生成 ⌘P 列表，切换已有面板不连接 SSH。⌥⌘P 限当前 macOS 窗口，独立于区域和位置历史。“全部标签”与 ⌘P 共用 SearchPalette，和 FilePalette 互斥。后续正文入口要保持浮层互斥、输入法与项目归属校验，⌘F 仍查当前内容。
- `Scripts/test.sh CoreTests ProjectTests TerminalTests SSHTests`、旧原型 21 项、`Scripts/check-layout-v2.sh` 和 `git diff --check HEAD` 通过，见 `.build/ux-b4-retest.log`。标题栏 170 pt 重叠已修复并加测。12 标签 30 轮、同名项目、模拟 SSH 中断、PTY 与菜单见 `Tests/ProjectTests/PanelNavigationTests.swift` 和 `docs/ux-review/phase5-*.png`。默认跳过项见 Phase 5。两轮 Release WorkspaceBench tabs 含离屏绘制 P95 为 18.0 / 16.9 ms，首次显示最长 281.9 / 106.1 ms，Phase 7 作同条件复核。所有构建和测试均已结束，无待启动服务。未更新试用包。
- B5 [Phase 6](./ux-plan.md#phase-6)。⇧⌘F 和双 Shift 共用 `FilePalette` 外壳，⌘F 仍查当前内容。正文查询、位置历史、区域切换独立。确认后文件区保留本次结果，关闭或换面板即清理。正文查找使用路径快照，目录事件不重扫正文，确认时复核文件。图片 `docs/ux-review/phase6-*.png` 来自合成项目的原生离屏测试，未启动应用。
- `Scripts/test.sh ProjectTests ReaderTests TerminalTests CoreTests GitTests`、`Scripts/check-layout-v2.sh`、旧原型 21 项和 `git diff --check HEAD` 通过，见 `.build/ux-b5-{groups,compatibility,offscreen}.log`。默认跳过钥匙串。已单跑 Release 五万路径及 100 MiB 正文基准，完整命令见 Phase 6，正文首批 P95 66.39 ms、取消至任务退出最长 6.36 ms，见 `.build/ux-b5-release.log`。关注关闭后进程内存、标签首次显示波动。所有测试与构建已结束，无待启动服务，试用包仍为 Phase 1–3。
- B6 [Phase 7](./ux-plan.md#phase-7) 已在本工作区交付并复核。最终试用包 `dist/ux-phase-7/Workspace.app` 0.1.0（1）arm64，Workspace Local Signing，严格签名与原四包主程序校验通过。候选主程序 SHA-256 `8187d8ae220970989904531698e58e832561a208ecf680a4e718daae258cb6c1`。已结束构建和测试，无待重启服务。
- [同机对照和局限](./ux-review/phase7-benchmarks.md)及[试用清单](./acceptance.md#体验升级候选版)。本机证据在 `.build/ux-b6/`，含 `all-final.log`、`compat-final.log`、`search-final.log`、`final-comparison.log`、`memory-final.log`、`idle-final.log` 和 `signature.log`。注意真实屏幕延迟、输入法、旁白、内存和回退风险。旧版和候选共用数据，切换前退出并分别另存布局和项目记录。
- 停在 [Phase 8 真机验收](./ux-plan.md#phase-8)。缺少本机候选包的五项对照、一次日用及明确认可。交接已成功，B6 未到全局终点，保留当前写入者、auto、efficient 和接力授权。没有新后继或待回收任务。
- 恢复指令 “在 B6 原会话按 docs/ux-plan.md、docs/ux-plan-relay.md 复核授权、所有者、令牌、main、HEAD、未提交清单和摘要。核对反馈与 Phase 7 · 8187d8ae2209 的对应关系，继续 Phase 8，核实问题并在需要时重开责任阶段。保留待验项，全部必需检查通过且用户明确认可后方可完成。”
