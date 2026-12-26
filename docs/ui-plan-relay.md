# UI 升级接力

- 授权与阶段状态见 [阶段主表](/Users/roderick/gitlocal/dlyqs/workspace/docs/ui-plan.md#阶段主表)。auto 全程，efficient，自适应 1–3 阶段，仅串行，同目录 main。禁止安装、提交、发布、改用户数据、真实凭据与远端、GUI 启动或自动化。仅命令行、临时主目录、离屏与本机隔离样本。Phase 8 必须用户实测及明确验收。
- 工作区 /Users/roderick/gitlocal/dlyqs/workspace，项目 767f2b11-0299-4da4-b7b9-bd153b56c39e，host local。基线 main 2dfa280f92118e85b8042db972cf2dc78e61c605，初始干净，业务同 207b729。
- 计划 /Users/roderick/gitlocal/dlyqs/workspace/docs/ui-plan.md，记录 /Users/roderick/gitlocal/dlyqs/workspace/docs/ui-plan-relay.md
- /Users/roderick/gitlocal/dlyqs/dev-workflow-skill/SKILL.md
- /Users/roderick/gitlocal/dlyqs/dev-workflow-skill/references/efficient-execution.md
- /Users/roderick/gitlocal/dlyqs/dev-workflow-skill/references/conversation-relay.md

## 归属和恢复

- state blocked
- token 4E9052CE-E9D3-4B0C-AE7C-DBE0F22BE5B6
- 当前唯一写入者 01a2b35d-5049-7fe0-a529-e237bca05f7d，host local，UI-B8 固定 Phase 8。UI-B7 已释放唯一写入权。
- UI-B8 已按令牌 4E9052CE-E9D3-4B0C-AE7C-DBE0F22BE5B6 收到单独启动，复核 released 归属、会话 ID、授权、路径、分支、HEAD、168 项清单、工作树与构建输入摘要、候选签名和保留包后记录 accepted。起点摘要 b00295fd19765a8a692082d3f979a93ca7bcd85c75ae55a9b01757f8d919bc85。无并行派工、未合入结果或遗留测试服务。
- UI-B7 按令牌 B2B4073B-593A-4B69-87A2-B377F0199784 先记录 accepted 再执行。起点摘要 1a7956bb9d510cf46317728170859e1c8991969bd1dd23d243ffdc1448bb2097。
- 交接历史　UI-B1（Phase 1，01a2b26c-dd0d-7f03-a557-bc8bdc4a91f2）→ UI-B2（Phase 2，01a2b28b-0f8a-7f31-81a6-1c368e1190c6）→ UI-B3（Phase 3，01a2b29f-3274-7421-986a-522fc5ad343e）→ UI-B4（Phase 4，01a2b2b3-ec10-7971-ac00-e52381364143）→ UI-B5（Phase 5，01a2b2c4-6e36-7693-b096-eff7d2da6611）→ UI-B6（Phase 6，01a2b2de-53cc-77f2-a51f-1605d151d879）→ UI-B7（Phase 7，01a2b2fb-4846-7600-8039-7d096f3561c2） → UI-B8（Phase 8，01a2b35d-5049-7fe0-a529-e237bca05f7d）。
- 用户首会话 01a2b26c-dd0d-7f03-a557-bc8bdc4a91f2 的原话和设置见[阶段主表](./ui-plan.md#阶段主表)，未收到范围变更。按计划“请高效执行模式完成”已授权使用 Codex 新会话串行轮换、观察与单独启动，全程自动至 Phase 8 的人工验收关口。
- 本轮令牌只使用一次，已依次记录 accepted、executing。UI-B8 仍归当前会话，无后继。暂停在用户实测关口，保留 auto、原范围及 efficient 串行设置。不得重复启动、代签或另开会话。

## 决定与证据

- [架构与约束](./overview.md) · [首版和启动](./ui-review/phase1.md) · [窗口切换](./ui-review/phase2.md) · [Git 审阅](./ui-review/phase3.md) · [Git 操作](./ui-review/phase4.md) · [搜索与阅读](./ui-review/phase5.md) · [终端和其他界面](./ui-review/phase6.md)。
- [候选、试用与复核](./ui-review/phase7.md) · [两轮原始统计](./ui-review/phase7/timing.md) · [复测命令](./ui-review/phase7/reproduce.md)。本批延后创建标题控件，调整大文档首段与表格交付、关闭时释放 TextKit 对象，优化 Git 状态和差异高亮，补充显示设置、焦点、兼容与隔离回归。详见主表下的候选复测。额外新建独立阅读视图压力样本增长 10.3%，虽跟踪对象均释放，仍需观察高频开关文档。实际预览复用往返两轮增幅最高 0.16%。
- 版本 0.1.0 (1)，dist/ui-p7/Workspace.app，主程序 SHA-256 59367ca626f79b6b267ccbf3027fb938d17eccccd379c1cad883f732a200818c，dist/ui-p7/source.patch 为 6580eec7cd79f33d46a639e1fb5cc5a8ed24e83ab67b72a04fb1b0bbf40ec6a2。代码已在交付工作区，无需恢复补丁。原版、dist/ui-p1 和 dist/ui-p3 保留。三版可能共用用户数据。不要自动打开。日志与隔离夹具在 .build/ui-p7，构建目录不属于交付差异。
- 只在专用隔离仓库与本地 bare 远端写入 Git，GIT_ALLOW_PROTOCOL=file。不得启动 GUI、自动操作界面、接触真实账号、钥匙串、生产 SSH、外部远端、备份或操作用户数据。禁止在交付仓库提交、安装或发布。
- [UI-B8 试用入口](./ui-review/phase8.md) · [核对与证据](./ui-review/phase8/verify.md) · [本轮记录](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/record.md)。18 个隔离仓库在 dist/ui-p8/run01，下次用新编号重建，禁止覆盖原记录。脚本、模板和说明在 docs/ui-review/phase8。候选 GitKit 在另建副本完成三份差异和五组预览取消、提交与保留项核对。README 与概览区分新旧入口。未改应用、构建输入和已交付包。没有待收回的工作或需重启的服务。
- [恢复条件](./ui-plan.md#用户实测进度)　未收到本轮用户真机观察、日用、评分、原版（默认 52b79e351147）与候选（59367ca626f7）及常用 WebStorm 的 A–D 实测或明确结论。保留 36 条空白记录，离屏与模拟数据只作工程证据。收到反馈后在本会话复核授权、批次、基线和实测版本，只补缺项。用户提供的数据以脱敏结果为限。出现回归先重开责任项，未满足全部必要条件不得宣布完成。
- 续接提示　继续 docs/ui-plan.md 的 UI-B8。读取本记录与用户实测进度，核对新增反馈，按 Phase 8 比较原始用时、动作、误操作及三项评分，复核明确验收结论。不改用户数据，不启动 GUI，不创建后继。

## UI-B8 交付基线

工作树摘要为 `3d0c7a7a88a02e7a919bccfa7d788f753a761d8d2f1f047755107c57ab9c4080`。在仓库根目录按以下命令复算。排除动态计划和接力文件，生成日志、构建产物、独立试用仓库与填写副本由 Git 忽略。初始工作树干净，以下为 UI-B1 至 UI-B8 累计变更，67 项修改与 105 个未跟踪文件。

```bash
{ git diff --binary HEAD -- . ':(exclude)docs/ui-plan.md' ':(exclude)docs/ui-plan-relay.md'; git ls-files --others --exclude-standard -z -- . ':(exclude)docs/ui-plan-relay.md' | xargs -0 shasum -a 256; } | shasum -a 256
```

```text
 M Packages/WorkspaceKit/Sources/AccountsKit/AccountCard.swift
 M Packages/WorkspaceKit/Sources/AccountsKit/AccountsModel.swift
 M Packages/WorkspaceKit/Sources/AccountsKit/AccountsView.swift
 M Packages/WorkspaceKit/Sources/GitKit/GitClient.swift
 M Packages/WorkspaceKit/Sources/GitKit/GitDiff.swift
 M Packages/WorkspaceKit/Sources/GitKit/GitRepository.swift
 M Packages/WorkspaceKit/Sources/GitKit/GitStatus.swift
 M Packages/WorkspaceKit/Sources/GitKit/GitWrites.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/BranchViews.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/CodeView.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/CommitModel.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/CommitTable.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/FileSearch.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/GitActions.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/GitText.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/MarkdownPane.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/PanelViews.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/ProjectLibrary.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/ProjectSession.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/ProjectViews.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/ProjectWindowModel.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/ReadingHistory.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/TreeAndCommitViews.swift
 M Packages/WorkspaceKit/Sources/ProjectKit/Viewers.swift
 M Packages/WorkspaceKit/Sources/ReaderKit/MarkdownRenderer.swift
 M Packages/WorkspaceKit/Sources/ReaderKit/MarkdownSource.swift
 M Packages/WorkspaceKit/Sources/ReaderKit/ReaderView.swift
 M Packages/WorkspaceKit/Sources/SSHKit/SSHProfile.swift
 M Packages/WorkspaceKit/Sources/TerminalKit/TerminalSession.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/PanelContent.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/PanelHeader.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/PanelView.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/SSHLibrary.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/SSHPanel.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/SSHSession.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/TabBar.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/TileView.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/WorkbenchController.swift
 M Packages/WorkspaceKit/Sources/WorkbenchKit/WorkbenchWindow.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/AppDelegate.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/FilePalette.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/MainMenu.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/OpenList.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/OpenListViews.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/PanelNavigation.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/ProjectPanels.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/ProjectRegions.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/ServerForm.swift
 M Packages/WorkspaceKit/Sources/WorkspaceApp/TextResults.swift
 M Packages/WorkspaceKit/Sources/WorkspaceBench/GitBench.swift
 M Packages/WorkspaceKit/Sources/WorkspaceBench/ReaderBench.swift
 M Packages/WorkspaceKit/Tests/AccountsTests/AccountsTests.swift
 M Packages/WorkspaceKit/Tests/GitTests/ReadTests.swift
 M Packages/WorkspaceKit/Tests/GitTests/WriteTests.swift
 M Packages/WorkspaceKit/Tests/ProjectTests/OpenListTests.swift
 M Packages/WorkspaceKit/Tests/ProjectTests/PanelNavigationTests.swift
 M Packages/WorkspaceKit/Tests/ProjectTests/ProjectTests.swift
 M Packages/WorkspaceKit/Tests/ProjectTests/TextSearchTests.swift
 M Packages/WorkspaceKit/Tests/ProjectTests/WindowTests.swift
 M Packages/WorkspaceKit/Tests/ReaderTests/ReaderTests.swift
 M Packages/WorkspaceKit/Tests/SSHTests/ConnectionTests.swift
 M Packages/WorkspaceKit/Tests/TerminalTests/TerminalTests.swift
 M Packages/WorkspaceKit/Tests/TerminalTests/WorkbenchTests.swift
 M README.md
 M Scripts/test.sh
 M docs/overview.md
 M docs/ui-plan.md
?? Packages/WorkspaceKit/Sources/GitKit/GitCommitPreview.swift
?? Packages/WorkspaceKit/Sources/GitKit/GitWriteCheck.swift
?? Packages/WorkspaceKit/Sources/ProjectKit/CommitReview.swift
?? Packages/WorkspaceKit/Sources/ProjectKit/CommitReviewView.swift
?? Packages/WorkspaceKit/Sources/ProjectKit/DiffColumns.swift
?? Packages/WorkspaceKit/Sources/ProjectKit/DiffLayout.swift
?? Packages/WorkspaceKit/Sources/ProjectKit/FilePreview.swift
?? Packages/WorkspaceKit/Sources/ProjectKit/ReviewSource.swift
?? Packages/WorkspaceKit/Sources/ReaderKit/ReaderStorage.swift
?? Packages/WorkspaceKit/Sources/TerminalKit/WorkspaceTerminalView.swift
?? Packages/WorkspaceKit/Sources/WorkbenchKit/Navigation.swift
?? Packages/WorkspaceKit/Sources/WorkbenchKit/WindowBar.swift
?? Packages/WorkspaceKit/Sources/WorkbenchKit/WindowSidebar.swift
?? Packages/WorkspaceKit/Sources/WorkspaceApp/SearchSurface.swift
?? Packages/WorkspaceKit/Sources/WorkspaceApp/StartView.swift
?? Packages/WorkspaceKit/Tests/GitTests/CommitPreviewTests.swift
?? Packages/WorkspaceKit/Tests/ProjectTests/GitOperationTests.swift
?? Packages/WorkspaceKit/Tests/ProjectTests/GitReviewTests.swift
?? Packages/WorkspaceKit/Tests/ProjectTests/OpeningBenchmark.swift
?? Packages/WorkspaceKit/Tests/ProjectTests/ReviewBenchmark.swift
?? Packages/WorkspaceKit/Tests/ProjectTests/SearchScopeTests.swift
?? Packages/WorkspaceKit/Tests/ProjectTests/SurfaceComparisonTests.swift
?? Packages/WorkspaceKit/Tests/ProjectTests/WorkspaceReviewTests.swift
?? Scripts/check-ui-compatibility.sh
?? docs/ui-plan-relay.md
?? docs/ui-review/phase1.md
?? docs/ui-review/phase1/after-empty-640.png
?? docs/ui-review/phase1/after-recent-1280.png
?? docs/ui-review/phase1/after-review-1280.png
?? docs/ui-review/phase1/after-review-640.png
?? docs/ui-review/phase1/after-terminal-1280.png
?? docs/ui-review/phase1/after-triple-1100.png
?? docs/ui-review/phase1/before-empty-640.png
?? docs/ui-review/phase1/before-recent-1280.png
?? docs/ui-review/phase1/before-review-1280.png
?? docs/ui-review/phase1/before-review-640.png
?? docs/ui-review/phase1/before-terminal-1280.png
?? docs/ui-review/phase1/before-triple-1100.png
?? docs/ui-review/phase1/switching.md
?? docs/ui-review/phase2.md
?? docs/ui-review/phase2/switcher.png
?? docs/ui-review/phase2/switching.md
?? docs/ui-review/phase3.md
?? docs/ui-review/phase3/columns.png
?? docs/ui-review/phase3/narrow.png
?? docs/ui-review/phase3/source.png
?? docs/ui-review/phase3/timing.md
?? docs/ui-review/phase3/unified.png
?? docs/ui-review/phase4.md
?? docs/ui-review/phase4/branches.png
?? docs/ui-review/phase4/conflict.png
?? docs/ui-review/phase4/narrow.png
?? docs/ui-review/phase4/push.png
?? docs/ui-review/phase4/wide.png
?? docs/ui-review/phase5.md
?? docs/ui-review/phase5/before.png
?? docs/ui-review/phase5/files.png
?? docs/ui-review/phase5/filters.png
?? docs/ui-review/phase5/text.png
?? docs/ui-review/phase5/timing.md
?? docs/ui-review/phase6.md
?? docs/ui-review/phase6/accounts-900-light.png
?? docs/ui-review/phase6/accounts-before.png
?? docs/ui-review/phase6/compact.png
?? docs/ui-review/phase6/disconnected.png
?? docs/ui-review/phase6/narrow-failure.png
?? docs/ui-review/phase6/scroll.png
?? docs/ui-review/phase6/server.png
?? docs/ui-review/phase7.md
?? docs/ui-review/phase7/after-commit-420.png
?? docs/ui-review/phase7/after-commit-884.png
?? docs/ui-review/phase7/after-compact-150.png
?? docs/ui-review/phase7/after-empty-640.png
?? docs/ui-review/phase7/after-recent-1280.png
?? docs/ui-review/phase7/after-recent-1440.png
?? docs/ui-review/phase7/after-review-1280.png
?? docs/ui-review/phase7/after-review-1440.png
?? docs/ui-review/phase7/after-review-640.png
?? docs/ui-review/phase7/after-review-884.png
?? docs/ui-review/phase7/after-switch.png
?? docs/ui-review/phase7/after-terminal-1440.png
?? docs/ui-review/phase7/after-triple-1100.png
?? docs/ui-review/phase7/before-commit-420.png
?? docs/ui-review/phase7/before-commit-884.png
?? docs/ui-review/phase7/before-compact-150.png
?? docs/ui-review/phase7/before-empty-640.png
?? docs/ui-review/phase7/before-recent-1280.png
?? docs/ui-review/phase7/before-recent-1440.png
?? docs/ui-review/phase7/before-review-1280.png
?? docs/ui-review/phase7/before-review-1440.png
?? docs/ui-review/phase7/before-review-640.png
?? docs/ui-review/phase7/before-review-884.png
?? docs/ui-review/phase7/before-switch.png
?? docs/ui-review/phase7/before-terminal-1440.png
?? docs/ui-review/phase7/before-triple-1100.png
?? docs/ui-review/phase7/compact.swift
?? docs/ui-review/phase7/contrast.swift
?? docs/ui-review/phase7/read-switch.swift
?? docs/ui-review/phase7/reproduce.md
?? docs/ui-review/phase7/residency.swift
?? docs/ui-review/phase7/timing.md
?? docs/ui-review/phase8.md
?? docs/ui-review/phase8/record.md
?? docs/ui-review/phase8/trial.py
?? docs/ui-review/phase8/verify.md
```
