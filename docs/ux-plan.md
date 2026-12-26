# Workspace 体验升级计划

2026-12-26 · 已授权执行 · [看静态界面示意与现状实图](./ux-review/index.html) · [架构](./overview.md) · [已有平铺规则](./window-redesign-plan.md#排布规则)

**目标场景**　终端正在跑测试，你想确认一处改动。双击 Shift，输入 `源码/main.swift:5`，回车看第 5 行。在三处同显的布局里，右边仍是刚才的 Git 差异，下方继续滚动输出。按 `⌥⌘0` 回到原终端，接着输入。中途取消查找，整个界面不动。

建议先评审方案，第一版只做到 **Phase 3** 供试用。这三阶段就可以判断最影响日常使用的两处改变是否值得保留。Phase 4–5 减少找回位置的成本，Phase 6 再补项目正文查找。把“70 分”当作使用反馈，最终看日常任务中还要多少次重新找位置、误切和切回其他工具。

## 目标与通过条件

- **找文件**（Phase 1、4）　用户明确优先文件名、路径和最近记录。双击 Shift 后无需输入就能看到本项目最近文件，输入相对路径能区分同名文件，回车直达，Esc 回原处。无需先切到文件视图或展开目录。
- **同屏和切回**（Phase 2、3）　一个项目面板内可同时看到文件、Git 和同一个运行中的终端。一次操作回到上一区域。缩窄、再放宽、换标签、移动面板后，保留进程、选中项、草稿和阅读位置。
- **少走重复路径**（Phase 4–6）　从差异看源码后能退回同一处，从十几个标签里能直达具体面板，查正文能在命中间往返。搜索范围和操作去向在确认前可见。
- **愿意日用**（Phase 7、8）　宽窄窗、深浅色、旁白和真实输入法都能走通主流程。与旧版用同一任务对照，既要减少手动切换，又要守住启动、切换和输入响应预算。工程检查与用户试用分开记录。

## 审视依据与取舍

以 `main` 的 `ab93c6c` 源码和本次离屏测试为准。下文把原界面中平铺的“窗口”称为**面板**，外层是 **macOS 窗口 → 标签页 → 面板**。项目面板内的终端、文件和 Git 称为区域。示意图为评审提案，未运行新界面。

| 现在可以核实的行为 | 对工作流的影响与改法 |
| --- | --- |
| [打开列表](../Packages/WorkspaceKit/Sources/WorkspaceApp/OpenList.swift)按空格过滤工作台对象，同一目录只保留首个面板供跳转。[⌘P 实图](./ux-review/palette-light.png)中项目列了“切换过去”和“再开一个窗口”。[菜单](../Packages/WorkspaceKit/Sources/WorkspaceApp/MainMenu.swift)里的 ⌘F 发给当前响应者。 | 输入项目内的文件名没有对应入口，多开后也选不到具体现场。保留两组旧键，新增明确限定在当前根目录的文件查找。 |
| [ProjectPanel](../Packages/WorkspaceKit/Sources/WorkspaceApp/ProjectPanels.swift)按需创建并保留三种视图，`SwitchingView` 每次只显示一个。`⌘D` 从项目分出的是新的普通终端，[测试](../Packages/WorkspaceKit/Tests/ProjectTests/WindowTests.swift)也明确验证此行为。 | 现有保活能力值得复用。现在可以另开同项目面板、切视图、固定、排布，但分屏无法直接展示刚才的终端。让原面板直接组合已有视图。 |
| [项目模型](../Packages/WorkspaceKit/Sources/ProjectKit/ProjectWindowModel.swift)只有一个文件查看器，文件和 Git 共用列表开关及宽度。[目录](../Packages/WorkspaceKit/Sources/ProjectKit/FileTree.swift)只加载已展开分支。[420 pt 的 Git](./ux-review/git-narrow-list-light.png)展开列表覆盖 260 pt。 | 过滤目录树会漏文件。并排后共用开关也会串动。拆开状态，给窄窗增加相邻变更直达和返回。 |
| [标签](../Packages/WorkspaceKit/Sources/WorkbenchKit/WorkbenchController.swift)默认取首个面板命名，自动排布可能另开标签。[640 pt 多标签样本](./ux-review/tabs-narrow-dark.png)只剩图标。图中正文是占位，蓝色是拖动预览。[面板头](../Packages/WorkspaceKit/Sources/WorkbenchKit/PanelHeader.swift)在 540、400、330、170 pt 逐级收起控件。 | 切换慢可能来自辨认、重新定位和不确定的落点。保住当前名称，增加带项目、区域和所属标签的切换列表。避免再叠一整排固定工具栏。 |

**实测范围**　Apple Silicon，macOS 27.2.1，Swift 6.4.2。`Scripts/test.sh CoreTests ProjectTests TerminalTests ReaderTests AccountsTests` 五组通过，钥匙串实测 `backgroundReadNeverPrompts` 按默认配置跳过。`node docs/prototypes/window-redesign.test.mjs` 通过 21 项。用 `WORKSPACE_RENDER_DIR` 导出原生测试图，抽查宽窄窗口、启动器、文件、Git 和账号，附图仅保留三张示例数据图。未启动 Workspace 或 WebStorm，未验证实际焦点手感、屏幕延迟或输入法。

**性能线索**　重新构建 Release 的 `WorkspaceBench tabs`，三标签切换 300 次，切换与排版 P95 1.3 ms，含整窗位图中位数 13.0 ms、P95 17.5 ms、最长 74.3 ms，首次显示最长 115.0 ms。此基准用 `BenchPanel` 包装内容，没有覆盖项目内三视图切换。暂不重写平铺引擎，优先补真实项目容器的测量。

**参考与边界**　借鉴 WebStorm 的[默认展示最近文件与按名查找](https://www.jetbrains.com/help/webstorm/searching-everywhere.html)、[历史位置前进后退](https://www.jetbrains.com/help/webstorm/navigating-through-the-source-code.html)和[独立的项目正文搜索](https://www.jetbrains.com/help/webstorm/finding-and-replacing-text-in-project.html)。本计划将双 Shift 专用于文件。保留 Swift 6、SwiftPM、macOS 15 部署目标与 Apple Silicon 优先验证范围，继续采用原生 AppKit、SwiftUI、只读文件和 Markdown，不引入代码编辑、语言服务、符号索引、替换、远程文件搜索或全局常驻侧栏。保留原有固定视图、SSH、账号、Git 信任与确认流程。提议的六个新增组合键和现有 `MainMenu.swift` 明列的键位没有重叠，仍须验证系统、输入法和终端冲突。新增尺寸、排序和预算均为建议值。

## 阶段主表

交付目录 `/Users/roderick/gitlocal/dlyqs/workspace`，规划分支 `main`。本计划独立于旧计划的授权和进度。仅本表维护阶段状态，取值为 `pending`、`in_progress`、`completed`、`blocked`。硬前置只表示必需产物，解除须写明替代证据。

```text
execution mode: auto
automatic start phase: none
automatic stop phase: none
conversation relay: on
relay authorization: "[ux-plan.md](docs/ux-plan.md) 请高效完成该计划"
scheduling: efficient
batch policy: adaptive
phases per conversation: 3
workspace policy: shared_saved_project
workspace authorization: 高效执行的当前目录与当前分支默认规则，单写入者，全部剩余阶段，Phase 8 须用户试用
workspace path: /Users/roderick/gitlocal/dlyqs/workspace
branch: main
plan path: /Users/roderick/gitlocal/dlyqs/workspace/docs/ux-plan.md
skill path: /Users/roderick/gitlocal/dlyqs/dev-workflow-skill/SKILL.md
efficient reference: /Users/roderick/gitlocal/dlyqs/dev-workflow-skill/references/efficient-execution.md
relay reference: /Users/roderick/gitlocal/dlyqs/dev-workflow-skill/references/conversation-relay.md
relay adapter: codex_conversations
handoff path: /Users/roderick/gitlocal/dlyqs/workspace/docs/ux-plan-relay.md
```

| ID | 主题 | 目标 | 硬前置 | 状态 | 实际产出 | 备注 |
| --- | --- | --- | --- | --- | --- | --- |
| [Phase 1](#phase-1) | 双 Shift 找文件 | 最近、文件名、路径、行号直达 | 无 | completed | 双 Shift、⌥⌘O 与标题栏入口，项目路径清单、最近记录、行号定位及固定面板路由 | 四组回归与 5 万文件 Release 通过，真机见 Phase 8 |
| [Phase 2](#phase-2) | 同屏保留原终端 | 文件或 Git 在上，终端在下，焦点可往返 | 无 | completed | 内容与原终端同屏、收起恢复、区域焦点和 v2 恢复 | 100 轮 PTY、原版互读、快速重开和三组复测通过 |
| [Phase 3](#phase-3) | 文件与 Git 对照 | 三处同显，查找落在正确区域，窄窗可逆 | 1、2 | completed | 三处同显、窄窗恢复、Git 相邻变更、试用包和六幅离屏图 | B3 复测含连续重建仓库 50 轮，真机见 Phase 8 |
| [Phase 4](#phase-4) | 阅读与审查 | 文件位置历史、预览、从差异跳转与返回 | 1、3 | completed | 面板内 50 项位置历史、可取消预览、路径操作与差异双向定位 | 六项专项、五组回归与布局互读通过 |
| [Phase 5](#phase-5) | 多面板切换 | 直达已开面板，标签可辨，新增位置明确 | 无 | completed | ⌘P 按面板直达、⌥⌘P 切回、全部标签、操作搜索和新增落点提示 | 12 标签 30 轮、四组回归与原型通过，首次显示波动见 Phase 7 |
| [Phase 6](#phase-6) | 项目正文查找 | 独立入口，结果预览、定位和往返 | 1、4 | completed | ⇧⌘F、按项目筛选、预览、定位高亮和逐项往返 | 五组回归通过，100 MiB 正文和五万路径均在预算内 |
| [Phase 7](#phase-7) | 全局体验与工程交付 | 统一反馈、辅助功能、性能和兼容验证 | 1–6 | completed | 焦点、确认和恢复入口，查询框内存修复，独立签名候选包与试用清单 | 11 组回归、布局互读、原型与 [Release 对照](./ux-review/phase7-benchmarks.md)已核验，屏幕与日用待 Phase 8 |
| [Phase 8](#phase-8) | 日用验收 | 同场景对照，确认能否替代日常操作 | 7 | blocked | [真机清单和反馈模板](./acceptance.md#体验升级候选版)已核对候选包 | 缺用户在 Mac 上的五项对照、一次日用反馈及明确认可 |

## 执行排期

推荐单会话串行 1 → 2 → 3 → 4 → 5 → 6 → 7 → 8，同时写入者上限 1。假设功能阶段各需 1–2 轮构建与验证，核心工作共享菜单、焦点、面板模型和同一台 Mac 的离屏测试。并行 1、2 或插入 5 至多省一轮，隔离构建、回收冲突与重验会抵消收益。先测按键和原终端，再组合，避免先做完整布局后返工。4 紧接 3 复用 Git 样本，6 复用 1、4 的查找与定位能力，最后统一跑昂贵的 Release 对照。用户试用时间另计。接力是顺序换会话，排期本身不授权派工。

**评审后可选命令**　“高效执行 `docs/ux-plan.md` 到 Phase 3，交付试用包后停止。” 这是示例。第一轮建议到此，Phase 3 的试用反馈可提前记录，不设额外人工关口。若授权全程则继续到 Phase 8，缺少必要的用户实测时按阻塞规则处理。

## 实施与验收

下文源码名以 `Packages/WorkspaceKit/Sources/` 为基准，测试组在同包 `Tests/`。每阶段先检查当前代码和关联测试，除明确写为用户实测的项目外，所列验证由助手完成。沿用[项目验证边界](./overview.md#数据与诊断)，助手只做无界面测试、离屏排版和受控数据检查，不启动图形应用或使用 UI 自动化。

### Phase 1

**双击 Shift → 选文件 → 在原项目打开。** 先以含两个同名文件的临时目录和运行中的项目终端，以合成事件走通实际菜单、浮层和查看器，再扩大到大仓库。只演示弹框或过滤已展开的目录不算完成。

1. **范围**　以唤起时所在的 macOS 窗口、标签、面板 ID 和 `ProjectSession.path` 为准，标题显示项目名，同名项目补上级目录。项目终端里 `cd` 不换根。普通终端没有项目身份，提供明确的“作为项目打开后查找”，显示将采用的根，确认才沿用原会话转换。SSH、账号、空白页不接管 Shift，不推断最近项目。项目或焦点归属失效就取消。
2. **输入**　新增菜单“在项目中查找文件”、标题栏放大镜和备用键 `⌥⌘O`。在工作台窗口内观察两次独立的 Shift 按下与松开，初值间隔 350 ms，第二次松开传递后再调起。单按、长按、其他按键、组合键、拖动、跨窗口、失活、改名、弹窗和输入法组字中断识别。提供关闭双 Shift 的选项。保留 SwiftTerm 的修饰键按下和释放，包括请求上报所有按键的终端程序。无需系统级监听。浮层互斥，可键盘操作，旁白读出选择。输入法选字优先于回车和 Esc。
3. **结果**　空输入显示本项目最近确认打开的文件，最近在前，重复打开置顶，显示相对路径，缺失项可移除，提供清空。尚无历史时给出可操作提示和首批路径。目录点击、查找确认、访达打开与文档内跳转成功均更新记录，滚过候选和恢复布局不更新。每项目上限暂定 30 条，只保存项目内相对路径和必要位置，跟随移除项目一起清理。没有项目记录时只在会话内保存。
4. **匹配**　精确相对路径、精确文件名、前缀、分段缩写、子串依次优先，同档按最近使用和稳定路径排序。支持中文、大小写、空格和 `PWinM` 匹配 `ProjectWindowModel.swift`。输入路径带 `/` 时约束目录顺序。末尾 `:行号` 从 1 开始，真实带冒号的完整文件名优先。↑↓ 只移动选择，结果更新不偷偷换掉手动选择。禁用时说明原因。无匹配、仍在索引、部分跳过、无权限分别显示。
5. **打开**　↩ 在发起面板的文件区打开，定位并短暂标出指定行。未指定行号时优先恢复该文件上次位置。⌘↩ 明确新建文件视图标签。若固定在其他视图，先显示目标，复用本标签中同根且已有文件区的最近面板，否则新开文件面板，空间不足时明确提示会开新标签。Esc 或浮层内 ⌘W 仅关浮层，返回原响应者和选区，点到别处不抢回。打开前及异步完成后复核目标和最新请求，删除、越界行、截断行有可恢复提示。

**落点**　`WorkbenchKit/WorkbenchWindow.swift` 与 `WorkbenchController` 传递事件意图，`WorkspaceApp/MainMenu.swift`、`AppDelegate.swift`、`ProjectPanels.swift` 决定项目和落点。复用 `OpenListViews.swift` 浮层的键盘和焦点规则，独立结果模型，避免改动 `Launcher` 三处打开列表的语义。`ProjectKit` 中由 `ProjectSession` 按需共享一份路径清单，查询与选中按面板隔离。扩展 `ProjectWindowModel`、`Viewers.swift`、`CodeView.swift`、`MarkdownPane.swift` 的定位接口，复用源码行，不在主线程重排整篇。

**枚举与隐私**　不依赖机器上的 `rg`。首次调用才在后台枚举，优先显示最近项。可信 Git 项目可经现有 `GitClient` 限定当前根，取受控和未忽略的新文件，按 NUL 拆分并核验实际存在。普通或未信任目录走原生只读遍历，不调用仓库程序，不隐式授信。排除 `.git`、符号链接、非普通文件，默认跳过依赖和构建目录，允许显式纳入项目内被默认过滤的文件并说明过滤规则。对文件系统根或主目录等过大范围先提示缩小范围。打开前再次核验真实路径包含关系，防同前缀目录和链接替换。收到现有目录事件后只更新受影响的路径，丢事件时可重建。分批返回，取消旧查询，按稳定 ID 选中，关闭最后一个面板释放缓存。文件查找不读全项目正文，不存查询、绝对外部路径和预览内容。

**通过**　`Scripts/test.sh ProjectTests TerminalTests CoreTests ReaderTests`。给 `OpenListTests`、`WindowTests` 和新查找测试加入事件序列与无界面窗口，覆盖旧键无冲突、相同项目两面板、嵌套根、跨项目隔离、未展开目录、重命名与删除、固定与新标签、无 Git、有忽略项、中文和超长路径。验证 `源码/main.swift:5` 命中第 5 行，切回终端 PID 不变，搜索取消无副作用。5 万文件按下文预算测试。真实中文输入法、终端程序和误触留给 Phase 8。

#### B1 工程记录 · 2026-12-26

- **入口和落点**　`WorkbenchWindow` 先向响应者传递最后一次 Shift 释放，再由 `WorkbenchController` 转交。接入 `PanelHeader`、`MainMenu`、`AppDelegate` 和 `ProjectPanels`。`FilePalette` 与 ⌘P 共用 `PalettePanel` 外壳和旁白提示。普通终端显示根目录待确认，固定面板按本标签最近使用顺序选择已有文件区。空间预告使用 `TabLayout.placement`。
- **范围和数据**　`ProjectFiles.swift`、`FileSearch.swift`、`ProjectSession`、`ProjectLibrary` 负责后台枚举、匹配、取消和最多 30 个相对路径及行号。常规清单按会话共享，显式包含忽略项时使用本次查找独享的临时清单，避免影响另一面板。枚举不读正文。可信 Git 项目使用受限的 `ls-files -z`，按目录事件更新相应分支。关闭最后一个面板清空清单。
- **定位**　`FileOpening` 在提交到界面前准备文件，使用 `O_NOFOLLOW_ANY` 并复核设备、文件标识、大小和修改时间。修改 `ProjectWindowModel`、`Viewers`、`CodeView`、`PanelViews`、`MarkdownPane`。显式按源码行打开 Markdown 时，纯阅读模式转到源码。离屏窗口暴露出 AppKit 挂载视图时会将第 5 行重置到第 1 行，现于挂载结束后恢复。复测实际顶行、高亮和最近行号均为 5。
- **回归**　`Scripts/test.sh ProjectTests TerminalTests CoreTests ReaderTests` 四组通过，Swift Testing 分别报告 49、23、23、9 项。常规运行跳过单独执行的五万文件基准和未启用的钥匙串实测 `backgroundReadNeverPrompts`。详见 `Tests/ProjectTests/{FileSearchTests,WindowTests,OpenListTests}.swift`。临时项目中运行受控 PTY，切换工作目录后仍按项目根解析，两个同名文件中打开 `源码/main.swift:5`，取消不切换，返回原终端 PID 一致。开启 Kitty 全键及释放上报后核对了两次按下与两次释放的完整字节。另覆盖输入法标记文本、跨窗口、重命名和删除、固定与新标签、普通终端确认、访达与文档跳转、同名项目、嵌套根、权限、链接替换、超长路径、截断、清理、最后一次请求及快捷键唯一性。`git diff --check` 通过。
- **负载复测命令**　用与 `Scripts/test.sh` 相同的宏插件路径。固定生成 src00 至 src99，每目录 500 个文件，固定编号无需随机种子，每组核验 6 个首项，生成和删除仅限测试临时目录。

```bash
source Scripts/swiftpm-env.sh
plugins="$(dirname "$(dirname "$(xcrun --find swiftc)")")/lib/swift/host/plugins/testing"
WORKSPACE_FILE_BENCH=1 swift test --package-path Packages/WorkspaceKit -Xswiftc -plugin-path -Xswiftc "$plugins" -c release --filter 'ProjectTests.ProjectWindows/fileSearchBenchmark'
```

- **Release 离屏结果**　Apple M4、macOS 27.2.1、Swift 6.4.2，1100 × 700。最终复测启动构建前 1/5/15 分钟负载为 12.23 / 11.97 / 11.33。首次松键至可聚焦输入框 61.51 ms，首批路径 82.94 ms，5 万路径完成 155.35 ms。下表耗时单位 ms，测到离屏输入框获取焦点和正确结果可读取，不含屏幕呈现。首次独立测量热态 P95 分别 27.16 与 47.30 ms，两轮均在预算内。

| 项目 | 次数 | P50 | P95 | 最长 |
| --- | ---: | ---: | ---: | ---: |
| 第二次松开至输入框可用，热态 | 30 | 14.00 | 23.29 | 37.47 |
| 输入至正确首批，30 组 × 6 | 180 | 32.56 | 46.02 | 62.04 |
| 取消并关闭浮层 | 31 | 0.05 | 0.10 | 0.15 |

- **风险与后续**　独立测试进程物理内存基线 18.6 MiB，采样峰值 63.7 MiB，关闭内容 200 ms 后 62.6 MiB。已断言最后一个面板关闭后清单为空，进程占用仍高，原因待 Phase 7 配合重复开关与混合负载复核。真实中文输入法、系统键位冲突、旁白及屏幕延迟留 Phase 8。B2 从 Phase 2 开始，保留原终端与新的查找路径，Phase 3 验证联动并出试用包。

### Phase 2

**留住原终端。** 在项目标题栏“布局”中增加“内容 + 终端”，内容取最近文件或 Git，未选过时用文件。单视图继续作新项目默认。终端已经存在就直接展示原视图，首次需要时才创建。下方终端初始占约三分之一，可拖动调高、收起和恢复。收起把焦点归还上方，绝不发退出命令。

- `⌥⌘1/2/3` 仍分别指向终端、文件、Git。单视图照旧切换。在双区中，`⌥⌘1` 聚焦原终端，`⌥⌘2` 或 `⌥⌘3` 只切换并聚焦上方内容。点选与快捷键一致。新增 `⌥⌘0` 往返最近两个有效区域，弹层、后台刷新、布局回放不写入次序。标题栏明确区分“当前输入区域”和“也在显示的区域”。焦点用区域边缘、选中名称及辅助功能状态共同表示。
- 将 `ProjectPanel` 的 `SwitchingView` 扩展为有限组合的容器，复用现有视图实例。外层 `TileView` 仍只含一个该项目的 `PanelView`，自由平铺、拖动和放大继续交给 `WorkspaceLayout`。不另造内层平铺树。区分意向布局、实际可见区域、当前焦点和上次非终端内容。面板内点击和第一响应者改变都更新区域，包括不取焦点的按钮。菜单、标题栏、查找、Markdown 命令跟随正确目标。
- `ProjectWindowModel` 拆开文件目录和 Git 列表的展开与宽度。`ProjectSession` 保留共用仓库、提交勾选与草稿。各面板独立保存区域、选中和位置，切换不能触发重复 Git 查询。保留 `⌘D` 的普通终端语义，在菜单中注明“新终端”，与“显示原终端”分开。
- 在 `WorkspaceCore/Layout.swift` 的 `ProjectPane` 用可选字段保存布局、比例及最近区域，旧字段 `view` 保留有效回退值。旧 v2 缺字段时按原样单视图打开，非法比例修正，未知模式局部降级。用旧版解码器回读。若做不到双向兼容，先改用独立版本文件并验证迁移与回退，禁止在原文件升版本触发隔离。固定面板保持单视图，先显式取消固定才能组合。

**通过**　`Scripts/test.sh CoreTests ProjectTests TerminalTests`。真实受控 PTY 跑交互程序，在同一个面板切换、收起、调整尺寸、换标签和跨窗移动 100 次，核对同一终端实例、PID、输出序号、尺寸恢复与唯一输入接收者。隐藏区域不收键盘，恢复后只执行一次按键。关闭面板仍提示隐藏程序。旧布局、重启、缺失目录和同根双面板均回归。重启只恢复目录和布局，不承诺恢复运行进程。

#### B2 · Phase 2 工程记录 · 2026-12-26

- `WorkspaceApp/ProjectRegions.swift`、`ProjectPanels.swift` 复用同一 PTY 和各区域视图。标题栏布局菜单、可拖动终端分隔条、收起按钮、输入区域描边、同时显示标记和旁白说明由容器及 `WorkbenchKit/PanelHeader.swift` 提供。通过 `PanelContent`、`WorkbenchWindow` 同时接收点击和第一响应者变化，保留已有双 Shift 事件次序。`MainMenu`、`WorkbenchController` 补 ⌥⌘0 及项目分屏的新终端说明。
- `ProjectWindowModel`、`ProjectViews` 分离列表开关及宽度。布局意向、当前区域、最近内容、上一有效区域与实际可见集合分开管理。`WorkspaceCore/Layout.swift` 兼容 v2，比例限定 18%–75%。`Scripts/check-layout-v2.sh` 在临时目录编译 ab93c6c 与候选版的真实布局读写器，旧写新读 1 个面板，新写旧读 2 种布局均通过。固定、缺字段、未知模式、越界比例、缺失目录与重启已回归。
- `Scripts/test.sh CoreTests ProjectTests TerminalTests` 通过，分别报告 24、51、23 项。默认跳过未启用钥匙串实测和 B1 已单跑的五万文件基准。见 `.build/ux-b2-phase2.log`、`.build/ux-v2-check.log` 及 `LayoutTests`、`WindowTests`、`OpenListTests`、`ProjectTests`。在两个离屏窗口间执行 100 轮调高、收起、还原、换标签和跨窗互换，真实 PTY 逐次核对序号、字符和 stty 尺寸。实例与 PID 未变，隐藏时按键 100 次均由文件区独占，关闭警告有效，恢复后输入无重复。`git diff --check` 通过。下一步 Phase 3 联动、宽窄离屏图与试用包。
- **重开**　Phase 3 三项独立测试通过，五组同跑时联动测试在终端焦点、PID 和实例联合断言上出现 19 次失败。见 `.build/ux-b2-phase3-regression.log`。先检查其它会话退出时的 PTY 生命周期，补回归后复测。
- **修复与复测**　新增 `TerminalTests/TerminalTests.swift` 用例，退出回调立即重开，修复前新 PID 也被结束（`.build/ux-b2-relaunch-before.log`）。旧清理会按已复用的设备号枚举，还会强制结束视图当下的进程。`TerminalKit/TerminalProcesses.swift` 与 `TerminalSession.swift` 现在按原 PTY 及会话 ID 筛选并复核原 PID。将联动测试的焦点、实例、PID 分开断言。原三组命令复跑通过 24、54、24 项，包含同视图重开、不同视图接替、后台进程回收、100 轮交互和 30 轮三处联动（`.build/ux-b2-phase2-retest.log`）。首次联合断言没有区分子项，不能单凭该日志断定全部 19 次的原因。继续五组复测并加测共享终端的本地 SSH。

### Phase 3

**让文件、Git 和终端一起工作。** 复用 Phase 2 容器。布局菜单用小示意图标和名称，当前项打勾。切布局只影响焦点面板。选“文件 + Git”或“文件 + Git + 终端”即就地组合，已有区域只改位置。文件名查找只替换文件区，Git 选择、滚动、筛选、提交草稿保持。区域内的“收起”与面板头的“关闭面板”文案、图标和旁白名称不同。

| 场景 | 建议布局与操作 |
| --- | --- |
| 三处同显 | 上方文件约 55%、Git 约 45%，终端横跨下方。已有区域用快捷键直接聚焦。对照布局中按 `⌥⌘1` 展开原终端并聚焦，可随时收起。 |
| 宽度不足 | 以项目可用内容宽约 980 pt 为起点，低于阈值时文件与 Git 改为原位切换，保留上次聚焦的内容。各自列表按实际子区域宽度折叠。窄 Git 差异给出上一个、下一个变更，切换保留勾选。 |
| 高度不足 | 以可用高约 480 pt 为起点，先保留正在输入的区域，其他区域按需切换。放宽或拉高恢复此前组合与比例，用户显式改布局则尊重新选择。阈值加回差，连续拖动不反复跳变。 |
| 无 Git 或权限受限 | 普通目录只提供文件与终端。未信任时保留日志和原有信任提示，不自动读取工作树。仓库消失时退至可用区域，提醒原因，恢复时不抢焦点。 |

**通过**　运行 `Scripts/test.sh CoreTests ProjectTests TerminalTests GitTests ReaderTests`，在原生 `ProjectPanel` 内组合检查，覆盖 1100 × 700 默认 macOS 窗口、1440 × 900、420 pt 面板和阈值两侧。测试从运行中终端查文件、取消、再打开，用 `⌥⌘0` 返回。再点选 Git 差异，用 `⌥⌘1` 直达原终端。重复 30 轮。确认 Git 日志与变更、Markdown、两个项目实例的焦点各自正确，布局及其他面板数不变，外层放大、双击间隙、拖放取消不退化。按下文方式生成首个试用包及宽窄、深浅色离屏图。

#### B2 · Phase 3 工程记录 · 2026-12-26

- **同屏与恢复**　`WorkspaceCore/Layout.swift`、`WorkspaceApp/ProjectRegions.swift`、`ProjectPanels.swift`、`ProjectKit/ProjectWindowModel.swift` 支持文件与 Git 对照及三处同显。拖动中线调宽，文件初始 55%，可调 35%–65%。宽度不足 980 pt 时上方原位切换，有终端的组合高度不足 480 pt 时保留输入区域。重新达到 1004 / 504 pt 时按意向恢复。固定面板仍为单视图。普通目录隐藏 Git 组合，仓库丢失时回退并提示，恢复后未固定面板保持当前焦点。
- **操作**　`WorkbenchKit/PanelHeader.swift`、`WorkbenchController.swift` 提供与排布一致的图标和选中标记，区分收起与关闭。`FilePalette.swift` 识别同标签已有文件区，打开不改 Git 选中、差异滚动位置、筛选、勾选和草稿。`ProjectViews.swift` 在窄 Git 区增加上一个、下一个变更。按离屏图消除了组合时重复的分支名。
- **验证**　`Scripts/test.sh CoreTests ProjectTests TerminalTests GitTests ReaderTests` 全组通过，分别报告 24、54、24、26、9 项，含默认跳过的钥匙串实测和单独运行的五万文件基准。追加 `swift test --skip-build` 过滤 SSHTests，本机密钥连接与恢复策略等通过。未启用的两项钥匙串与两项 Python 密码端点测试跳过。见 `.build/ux-b2-phase3.log`、`.build/ux-b2-ssh.log`。`Scripts/check-layout-v2.sh` 互读 1 / 4 种布局通过，`node docs/prototypes/window-redesign.test.mjs` 通过 21 项。
- **联动**　`Tests/ProjectTests/RegionTests.swift` 在原生离屏面板内跑 30 轮双 Shift 取消、同名文件路径定位至第 5 行、返回原终端、选择 Git 差异、直达同一 PID。核对差异实际顶行、提交选择、草稿、Markdown 命令、外层面板与标签不变。另测 979 / 980 / 988 / 1004 pt、479 / 486 / 504 pt、同根双面板、布局回放、放大、双击间隙、拖放取消、未信任与仓库移除恢复。见 `.build/ux-b2-regions.log` 和全组复测。
- **离屏证据**　`WORKSPACE_REGION_RENDER_DIR` 指向已建目录后运行 ProjectTests 即可导出。样本来自临时仓库，图中终端为受控演示输出，测试结论以日志为准。真实输入法、旁白、误触和屏幕手感留到 Phase 8。

| 尺寸 | 浅色 | 深色 |
| --- | --- | --- |
| 1100 × 700 窗口 | [三处同显](./ux-review/phase3-1100-light.png) | [三处同显](./ux-review/phase3-1100-dark.png) |
| 1440 × 900 窗口 | [两侧列表](./ux-review/phase3-1440-light.png) | [两侧列表](./ux-review/phase3-1440-dark.png) |
| 420 pt 内容 | [Git 与终端](./ux-review/phase3-420-light.png) | [Git 与终端](./ux-review/phase3-420-dark.png) |

**本地试用版**　[Workspace.app](../dist/ux-phase-3/Workspace.app) 位于 `/Users/roderick/gitlocal/dlyqs/workspace/dist/ux-phase-3/Workspace.app`。用 `Scripts/build-app.sh dist/ux-phase-3` 在新目录生成 Release arm64，0.1.0（构建 1），沿用 Workspace Local Signing 本机签名。`codesign --verify --deep --strict dist/ux-phase-3/Workspace.app` 通过，含 SSHAskPass。构建器报告 CommandLineTools 的可选链接搜索目录不存在，链接和签名均成功。原 `dist/Workspace.app` 主程序出包前后 SHA-256 一致。见 `.build/ux-b2-app.log`、`.build/ux-b2-signature.log`。没有启动或发布任何应用。

试用版共用 `~/Library/Application Support/Workspace/`。请先保存工作并退出旧版，另存 `layout-v2.json` 与 `projects.json` 后再试用。切回时退出试用版，保留新的数据副本再打开原包。旧版只还原单视图，再次保存时会丢掉组合字段。不要直接覆盖新数据。真实会话不随重启恢复。试用不阻塞下一阶段。

#### B3 · Phase 3 回归复核

- 首次五组同时运行通过（`.build/ux-b3-groups.log`），再次运行时 `comparisonRespectsTrustAndOuterLayout` 在共用等待函数超时（`.build/ux-b3-final.log`）。记录未区分首次识别、仓库移除和原位重建。暂停 Phase 4 验收，先核实并复测。
- `ProjectTests.swift` 将等待超时定位到调用行，保留原 8 秒上限。`RegionTests.swift` 同一面板连续五轮移除并重建仓库。原用例单跑十次、新用例单跑十次均通过（`.build/ux-b3-reproduce.log`、`.build/ux-b3-repeat-before.log`），原超时未能稳定复现。检查 `ProjectSession.swift` 发现事件批次内可并发启动多次仓库识别，且每次识别都会重建相同范围的文件监听。现合并并串行处理识别请求，监听根不变时保留原事件流。这两处竞态风险可从代码核实，无法单凭原日志认定超时原因。

- 处理后单独再跑十次，每次五轮均通过（`.build/ux-b3-reinit-after.log`）。五组回归、原版布局互读、原型规则及试用包严格签名复核通过，恢复 Phase 3 完成状态。

### Phase 4

**看过几个文件后还能回去。** 在文件路径行放后退、前进和可点击的上级目录，保留 `⇧⌘J` 定位目录树。树中方向键浏览只更新临时预览，回车或明确点击才确认，Esc 恢复原文件。双 Shift 的空输入仍按项目列出最近文件，不增加第二排文件标签。

- `⌘[`、`⌘]` 回退或前进**位置**，`⌥⌘0` 只切**区域**。面板内历史限 50 项，记录相对路径、源码行、阅读模式，或 Git 分区、提交、父提交、变更和差异位置。滚动更新当前项，连续预览合并，回退后跳到新位置时清空前进记录。历史只留内存，不记选区文字。已删文件跳过并提示。
- 工作树差异提供“在文件中查看”，从有效新行定位，删除行和历史版本不假装与当前文件同一行。历史提交只提供明示的“查看当前工作树文件”。反向从文件查看其变更，多个阶段并存时明确选已暂存或未暂存。加“拷贝相对路径”“拷贝路径与行号”“用默认程序打开”，复用已有访达、外部打开与确认边界。
- 改动 `TreeAndCommitViews.swift`、`PanelViews.swift`、`Viewers.swift`、`ProjectWindowModel.swift` 和项目菜单。跑 `ProjectTests GitTests ReaderTests`，验证 A 第 80 行 → B → Markdown 标题 → Git 差异 → 原路返回。覆盖同名、重命名、删除、外部修改、历史失效和跨面板隔离，返回不重放写操作。

#### B3 · Phase 4 工程记录 · 2026-12-26

- **位置历史**　`ProjectKit/ReadingHistory.swift`、`ProjectWindowModel.swift`、`Viewers.swift` 以及 `WorkspaceApp/{MainMenu,ProjectPanels}.swift` 接入 ⌘[ 与 ⌘]。每面板最多 50 项，含当前位置。只保存项目相对路径与源码行、模式或 Git 的条目标识、提交与父提交、差异行和展开状态。滚动更新当前项，回退后另选位置清空前进记录。回放时后台重新读文件或核对仓库，失效项跳过并提示，文件缩短时停在末行。固定面板跨区域须先取消固定。⌥⌘0 仍只切区域。
- **目录和路径**　`TreeAndCommitViews.swift`、`FilePath.swift`、`PanelViews.swift`、`ProjectViews.swift` 增加上级目录、复制路径及相对路径加行号、访达和默认程序入口。方向键预览用独立查看器，原文件、最近记录和布局不随预览改变。回车或单击确认，Esc 还原。窄窗预览期间临时缩窄目录，使正文左侧也可见。
- **审查**　文件菜单分列已暂存和未暂存变更。工作树差异标题可定位首个新增行，右键点具体新行可按该行跳转，`CodeView.swift` 在后台核对该行文本。已删除行没有按行跳转。历史提交和同时有未暂存变更的暂存版本只打开当前工作树文件，避免套用旧行号。历史提交不在现有日志列表时用其提交编号重新定位。没有增加 Git 写入入口。
- **专项测试**　`Tests/ProjectTests/ReadingHistoryTests.swift` 六项通过，见 `.build/ux-b3-context-menu.log`。从甲目录同名文件第 80 行到乙目录第 25 行，经 Markdown 链接定位标题第 3 行，进入差异，实际调用原生右键菜单跳到源码第 80 行，逐次后退核对差异顶行、阅读模式及文件顶行，再前进。回放保持最近文件次序、提交勾选、草稿和 Git 状态。另覆盖 420 pt 与宽窗目录按键、快速替换和取消、同项目双面板、上限、改名、删除、文件缩短、链接替换、过期差异、部分暂存、未授信仓库与合并提交父版本。快捷键唯一性及文案见 `OpenListTests.swift`。
- **全组复测**　`Scripts/test.sh ProjectTests GitTests ReaderTests TerminalTests CoreTests` 五组分别报告 60、26、9、24、24 项通过，含默认跳过的五万文件基准与真实钥匙串实测。覆盖 B2 原终端 100 轮与三处联动 30 轮。布局 v2 互读 1 / 4 种、旧原型 21 项及 `git diff --check HEAD` 通过。详见 `.build/ux-b3-retest.log`。未启动图形应用或调用外部默认程序，真实输入、旁白、屏幕手感和外部程序交互留到 Phase 8。未重建试用包。下一批从 Phase 5 的标签和面板切换开始。

### Phase 5

**在同一个 macOS 窗口找到正确面板。** 继续使用现有标签和平铺，不引入新的工作区层级。

- `TabBar` 优先保留当前标签的可读名称，手动命名始终优先。溢出时显示“全部标签”，带搜索、面板数、后台异常来源。自动名称尽量稳定，区分同名目录。显式标出“新标签页”“新面板”“新 macOS 窗口”的不同落点，替换含混的“窗口”提示。保留现有快捷键及关闭层级，测试对照表随文案同步。
- `⌘P` 中新增“已打开”分组，按当前 macOS 窗口优先、最近使用排序，展示标签名、项目、当前文件或区域和面板类型。按面板 ID 直达，后台只读描述，不为列出候选唤醒会话。新开是独立动作，底部提示随选择变化，切换已有 SSH 禁止新建连接。保留空白面板填入、账号单例、添加与管理服务器。另提供“回到上一个面板”菜单和候选键 `⌥⌘P`，限当前系统窗口，可跨标签。单纯切回不切子区域。
- 统一 `Launcher`、`OpenListViews`、`WorkbenchController`、`PanelHeader`。让自动新增在执行前说明“右侧 / 下方 / 新标签页”，预告与实际复用相同的选位计算。放大时提供“还原”和隐藏面板数量。密集布局里的图标要有工具提示、键盘菜单和旁白名称。可在 `⌘P` 以 `>` 查找导航、布局等安全操作并显示快捷键，复用菜单可用性，不接入会直接执行的写入或连接动作。
- 跑 `CoreTests ProjectTests TerminalTests SSHTests` 及旧原型规则。12 标签、同根 3 个面板、两个同名项目、断线 SSH 和放大状态下，不靠横向滚动即可直达目标。取消不切换，往返 30 次不增加面板、会话或连接。录入 640 pt 和正常宽度离屏证据。

#### B4 · Phase 5 工程记录 · 2026-12-26

- **标签与切回**　`WorkbenchKit/{TabBar,TerminalPanel,WorkbenchController,WorkbenchWindow}.swift` 优先给当前标签保留 144 pt，手动名称优先，项目同名时用能区分目录的路径后缀。普通终端用初始目录名或“终端”，不随进程标题变动。拥挤时点“全部标签”，也可从“显示”菜单进入，输入名称、文件或异常文字定位。⌥⌘P 在本 macOS 窗口跨标签切回，不更改项目区域或位置历史。拖动悬停时不记入最近面板。
- **打开列表**　`WorkspaceApp/{AppDelegate,MainMenu,OpenList,OpenListViews,PanelNavigation}.swift` 让 ⌘P 在打开浮层时按面板 ID 列出“已打开”，本窗口优先，按最近使用排序。显示标签位置、面板序号、类型、区域及确认过的文件，后台未创建内容时只读布局。新开、切换和主动连接分列，选中项改变时更新底部提示。输入 `>` 搜索可用的导航和布局命令，执行前再次核对菜单。分屏可能新建连接，未列入操作搜索。新增“显示 → 面板菜单”，⌘W 仍先关浮层或面板，空标签页时关标签页，⇧⌘W 关闭标签页。
- **落点**　`WorkspaceCore/WorkspaceLayout.swift` 让 `TabLayout.automaticPlacement` 同时用于提示与实际新增，保留原选位和尺寸规则。`TileView`、`PanelView` 与 `PanelHeader` 同步目标、还原按钮和隐藏数量。空白面板优先填入，主动新增可按紧凑尺寸选位。菜单及工具提示区分新面板、新标签页与新 macOS 窗口。
- **回归与修复**　首轮四组测试中，`TerminalTests.PanelHeaders.controlsCollapseInOrderAndCloseStaysVisible` 在 170 pt 宽处发现标题栏图标与菜单重叠 2 pt。其余三组通过，见 `.build/ux-b4-groups.log`。初始按钮标题曾被误用作宽度依据。现按是否放大和实际宽度显示摘要，低于 300 pt 时按钮只显示图标，提示和菜单保留数量。扩展 `WorkbenchTests.swift`，普通 120–1000 pt 与放大 120–640 pt 每 10 pt 验证无重叠。
- **专项验证**　`Tests/ProjectTests/{PanelNavigationTests,OpenListTests}.swift` 覆盖 12 标签、同根三个面板、同名两项目、预览和取消、后台不加载、放大时按 ID 直达隐藏面板、跨系统窗口排序与切回限制、菜单可用性和快捷键唯一性。30 轮往返逐轮检查终端 PID、位置与区域，前后面板 ID 和内容实例相同。用本地进程退出模拟 SSH 中断，切回后状态变化 0 次。另核对四种窗口尺寸下右侧、下方、新标签页和紧凑选位。离屏图见 [640 pt](./ux-review/phase5-tabs-640.png)、[1100 pt](./ux-review/phase5-tabs-1100.png)、[全部标签](./ux-review/phase5-all.png)、[已打开](./ux-review/phase5-opened.png)。
- **复测**　设置 `WORKSPACE_NAVIGATION_RENDER_DIR` 为已有测试输出目录，执行 `Scripts/test.sh CoreTests ProjectTests TerminalTests SSHTests`，四组通过，Swift Testing 分别报告 24、63、24、13 项。按默认配置跳过真实钥匙串、独立五万路径基准及 Python 密码端点。`node docs/prototypes/window-redesign.test.mjs` 21 项、`Scripts/check-layout-v2.sh` 双向互读 1 / 4 种和 `git diff --check HEAD` 均通过，见 `.build/ux-b4-retest.log`。

- **性能与边界**　`source Scripts/swiftpm-env.sh` 后运行 `swift build -c release --package-path Packages/WorkspaceKit --product WorkspaceBench`，再运行两次 `Packages/WorkspaceKit/.build/release/WorkspaceBench tabs`。每轮三标签切换 300 次，排版 P95 为 1.4 / 1.2 ms，含整窗离屏绘制的中位数为 13.3 / 12.9 ms，P95 为 18.0 / 16.9 ms，最长 66.5 / 70.7 ms。首次显示最长 281.9 / 106.1 ms，第一轮较高，第二轮未重现。见 `.build/ux-b4-bench.log` 和 `.build/ux-b4-bench-repeat.log`。尚未作交替对照，Phase 7 需复核首次显示及真实项目面板。未重建或启动图形应用，现有试用包仅含 Phase 1–3。系统键位、旁白与可见延迟留给 Phase 8。下一批进入 Phase 6 正文查找。

### Phase 6

**独立的正文查找。** `⇧⌘F` 直接查项目文本，`⌘F` 保持查当前内容。文件查找无结果时允许显式带词切换，禁止静默扩大范围。默认字面量，支持区分大小写、整词、目录和扩展名。按相对路径分组，显示行号与上下文。方向键预览，回车定位高亮，保留本次结果可逐项往返。关闭或切换项目清理查询。

沿用 Phase 1 文件范围和 Phase 4 位置历史，在 `ProjectKit` 后台限并发分批读取，遵循查看器的二进制判断和 10 MiB 边界，标明跳过、截断、结果上限与继续方式。取消后不交付过期结果。跑 `ProjectTests ReaderTests`，对合成清单核对命中集，覆盖中文、UTF-16、CRLF、超长行、不可读项、变更后重新定位以及快速改词取消。复测双 Shift 和终端回显，无正文查询时不得后台扫描正文。

#### B5 · Phase 6 工程记录 · 2026-12-26

- **入口与去向**　`WorkbenchController.swift`、`WorkspaceApp/{MainMenu,AppDelegate,FilePalette,TextResults}.swift` 增加“编辑 → 在项目中查找正文”及 ⇧⌘F。⌘F 仍发给当前响应者。文件查找没有结果时，可点按钮或按 ⇧⌘F 带词切换。普通终端先确认根目录。↑↓ 更新[结果预览](./ux-review/phase6-results.png)，↩ 在预告的文件面板[定位并选中原文](./ux-review/phase6-hit.png)。`ProjectWindowModel` 与 `ProjectViews` 在文件区保留本次结果，点上下箭头逐项查看，⇧⌘F 重开列表。关闭查找、切换面板或项目时清理。只有确认定位才记录阅读历史和最近文件。
- **搜索范围**　`ProjectKit/{TextSearch,TextMatches}.swift` 默认按不区分大小写的单行字面量匹配，最多 256 个 UTF-16 单元。整词边界按字母、数字和下划线判断。可限定相对目录和多个扩展名。非空有效查询等待 55 ms 后取文件清单快照，每批并发至多 4 个文件，按路径和源码位置交付，每页 300 处。翻页可续查同一文件。目录事件不触发正文重扫，可点刷新。沿用 `Viewers.swift` 的受限打开与解码，超过 10 MiB 时只查前缀内完整行。打开时按文件身份和命中上下文重新定位，歧义时提示刷新。`CodeView.swift` 在超长行尾部命中时只展示附近片段。
- **专项与修复**　`Tests/ProjectTests/TextSearchTests.swift` 首测在可信 Git 清单中发现权限不足的文件未计入跳过数（`.build/ux-b5-search.log`）。`ProjectFiles.swift` 现在记录元数据访问被拒项，仍排除链接。复测五项通过，覆盖 UTF-16、中文、CRLF、同一行多处、超长行、二进制、不可读和截断、603 处跨页、链接替换、改词取消、过期定位、输入法标记文本、固定面板、跨项目清理、原终端 PID 和回显。见 `.build/ux-b5-offscreen.log`。设置 `WORKSPACE_TEXT_RENDER_DIR` 为已有输出目录可导出两幅离屏图。
- **回归**　`Scripts/test.sh ProjectTests ReaderTests TerminalTests CoreTests GitTests` 通过，Swift Testing 分别报告 69、9、24、24、26 项，包含 `OpenListTests` 快捷键唯一性、双 Shift、PTY 100 轮、三处联动 30 轮。默认跳过未启用的钥匙串实测及下方两项单跑的负载测试。`Scripts/check-layout-v2.sh` 互读 1 / 4 种、旧原型 21 项与 `git diff --check HEAD` 通过。见 `.build/ux-b5-groups.log` 和 `.build/ux-b5-compatibility.log`。

**Release 复测**　与 B1 相同设备及工具链，构建前负载 2.51 / 3.33 / 5.31。正文为 100 个 1 MiB 文件，各在第 257 行放一个已知命中，另测无命中。计时从更新查询到模型可读，含等待时间，不含屏幕呈现。首次命中首批 67.40 ms、完成 203.39 ms、无命中完成 158.97 ms。取消在收到首批后执行，量至旧扫描任务退出，31 次均无过期结果。文件查找复用 `WindowTests.swift` 五万路径及离屏窗口，首次输入框 34.45 ms、首批路径 50.94 ms、建表完成 144.69 ms。详见 `.build/ux-b5-release.log`。

| 耗时（ms） | 次数 | P50 | P95 | 最长 |
| --- | ---: | ---: | ---: | ---: |
| 正文热态首批 | 30 | 64.58 | 66.39 | 66.60 |
| 正文热态完成 | 30 | 196.01 | 206.37 | 217.14 |
| 正文热态无命中 | 30 | 157.73 | 174.28 | 178.86 |
| 取消至正文扫描任务退出 | 31 | 4.25 | 5.26 | 6.36 |
| 双 Shift 热态输入框 | 30 | 11.43 | 14.35 | 14.36 |
| 文件热态首批 | 180 | 30.29 | 42.74 | 46.15 |
| 文件查找取消 | 31 | 0.05 | 0.08 | 0.10 |

```bash
source Scripts/swiftpm-env.sh
plugins="$(dirname "$(dirname "$(xcrun --find swiftc)")")/lib/swift/host/plugins/testing"
WORKSPACE_TEXT_BENCH=1 WORKSPACE_FILE_BENCH=1 swift test --package-path Packages/WorkspaceKit -Xswiftc -plugin-path -Xswiftc "$plugins" -c release --filter 'ProjectTests.ProjectWindows/(textSearchBenchmark|fileSearchBenchmark)'
```

**待复核**　测试进程物理内存基线、采样峰值、关闭后 200 ms 分别为正文 7.6 / 23.3 / 23.3 MiB、文件 36.0 / 75.8 / 74.8 MiB。单次观察不能判定泄漏。Phase 7 复核重复开关、混合负载、全应用对照和候选包。现有试用包仍为 Phase 1–3。未启动图形应用或进行界面自动化，真实输入法、系统键位、旁白和屏幕延迟等由用户在 Phase 8 验收。

### Phase 7

**检查整个应用并交付。** 在文件、Git、终端、SSH、账号与打开列表之间统一焦点提示、危险操作确认范围、加载/空结果/失败的说明和恢复入口。小尺寸优先保留对象名称、当前区域、关键告警与可达操作。失败显示原因和下一步，过期账号保留上次成功时间，后台变化不抢键盘。用合成状态验证，保持已有服务商、登录、授权和连接策略。

1. `Scripts/test.sh`、旧原型规则、布局兼容、受控 PTY、快捷键唯一性与辅助功能测试全部重跑。默认未启用的外部集成另列适用性。核对导航、标题、浮层、阅读区和输入目标，深浅色、增强对比度、减弱动态效果、长中文名、150 pt 极小面板均有可恢复路径。同步 `README.md`、`docs/overview.md`、`docs/acceptance.md`，注明按键、范围、布局、回退和实测缺口。
2. **出包**　Phase 3 和 7 各用 `Scripts/build-app.sh dist/ux-phase-3`、`Scripts/build-app.sh dist/ux-phase-7`，若已有用户产物则换新目录。用 `codesign --verify --deep --strict` 检查对应的 `Workspace.app`，记录构建版本、实际路径和签名方式。不覆盖正式版，不改签名配置。试用版默认共用数据目录，交付时注明先退出旧版、备份布局和项目记录，再试用。保留旧包和回退步骤，禁止覆盖用户新数据。
3. **匹配测量**　以 `ab93c6c` 与候选版在同一台 Mac、同一工具链、Release、相同窗口尺寸和合成输入下交替运行。记录机器、负载、样本数、P50、P95、最慢值及首次与热态。旧版没有的能力只报新数据和任务步骤。先用现有 `WorkspaceBench tabs/startup/mixed/memory/idle` 各模式和 `LaunchTimeline`。命令示例为 `source Scripts/swiftpm-env.sh`，再执行 `swift build -c release --package-path Packages/WorkspaceKit --product WorkspaceBench` 和 `Packages/WorkspaceKit/.build/release/WorkspaceBench tabs`。用 `ProjectTests` 的 Release 受控窗口补真实 `ProjectPanel`，避免让基准目标反向依赖应用。
4. **查找负载**　固定生成 100 个目录各 500 个文件，含 100 个同名入口、中文名和缩写，另附排除目录、坏链接和空目录。固定种子和预期首项。首次建表单列，热态 30 组相同查询。正文另固定 100 MiB 文本、已知命中及无命中各一组。记录首批、完成、取消耗时、峰值和关闭后的内存。只在缺证据处仿照 `LaunchTimeline` 补 OSLog signpost，记录阶段耗时、数量和取消原因，禁记按键、查询词、文件名与正文、命令、账号或主机。

| 建议验收预算 | 判定口径 |
| --- | --- |
| 项目文件查找 | 第二次松键至输入框可用 P95 ≤ 100 ms，空输入不等索引。5 万路径热态从最后一次输入至首批正确结果 P95 ≤ 80 ms。准备好前能输入、能取消。 |
| 项目内切换 | 热态 100 次，动作至正确响应者且布局完成 P95 ≤ 50 ms，0 次错投。300 次标签切换含离屏绘制 P95 ≤ 100 ms。新旧同场景若连续两轮退化超过 20% 要定位并复测。 |
| 正文查找 | 本地热态首批已知命中 P95 ≤ 300 ms，取消后 100 ms 内停止派发新读取，旧结果覆盖新查询为 0。 |
| 原有体验 | 沿用[性能预算](./workbench-plan.md#性能预算与测量)与[真机清单](./acceptance.md)。启动至终端输入 P95 ≤ 800 ms，五分钟空闲 CPU < 单核 1%。内存按原计划的空闲与混合场景分开报。离屏位图耗时与真机呈现分别验收。 |

#### B6 · Phase 7 工程记录 · 2026-12-26

- **首轮复核**　新测试中直接调用 `#require` 取出的闭包触发 Swift 6.4.2 类型检查断言，分开解包与调用后通过编译。计时函数已显式标注主执行器。离屏四组复测发现两处本阶段回归，打开列表的旁白名称混入操作提示，增强对比度的两种外观下焦点边框仍只有 2 pt。账号、SSH 通过。见本机 `.build/ux-b6/{debug,retest,functional}.log`。
- **焦点与窄窗**　`WorkbenchKit/{PanelView,PanelHeader,TabBar}.swift`、`WorkspaceApp/{ProjectRegions,ProjectPanels,OpenListViews}.swift` 区分当前面板、输入区域和列表选项。名称恢复为“打开”，将操作提示移到辅助功能帮助。离屏指定高对比外观会被映射为常规外观，边框现读取系统选项并监听变化。合成测试分别注入两种对比度，核对深浅色、2 / 3 pt 焦点边框、减弱动画、150 pt 长中文标题、告警与菜单。窄窗、放大和固定时保留区域名。见 `.build/ux-b6/{contrast,accessibility,release-build,lifetime}.log`。未更改系统选项。
- **确认与恢复**　`WorkbenchController`、`AppDelegate`、`OpenList`、`FilePalette` 和 `AccountsKit` 明示关闭、移除和清除记录的作用范围。删除服务器和移除最近项目确认后复核目标。面板菜单在极小尺寸仍可查看状态、处理异常、切换区域和放大。`ProjectKit/{ProjectViews,PanelViews,Viewers,ProjectSession,MarkdownPane}.swift` 增补空结果、重新识别仓库、重读文件、差异和日志入口及阅读区标签。`SSHPanel` 提示退出码并保留主动重连。过期账号显示上次成功时间，窄面板可横向滚动。未调整信任、服务商、登录和连接策略。
- **查找内存排查**　针对 B5，新增 `Tests/ProjectTests/PanelBenchmark.swift` 弱引用追踪。首测交替打开 60 次文件和 60 次正文查找，模型与浮层均释放，但预热后进程物理内存在 100 次内从 36.0 增到 40.1 MiB。单独检查合成测试进程的对象数量时，发现文本布局对象随次数增加。最小 AppKit 对照可在输入框取得焦点后复现，单独结束编辑不能消除。`PaletteEditor` 现按入口复用主查询框的编辑器，关闭时结束编辑并清空。合成中文组字、重新打开、撤销状态和正文定位后往返验证见 `.build/ux-b6/{heap-test,editor-retest,marked}.log`。详见[同机测量记录](./ux-review/phase7-benchmarks.md)。
- **文档与诊断**　[使用说明](../README.md#使用)、[架构](./overview.md#焦点反馈与恢复)、[验收清单](./acceptance.md#体验升级候选版)同步键位、适用范围、恢复、回退与待验项。`LaunchTimeline` 只观察已显示的本地终端，含项目终端，不为计时创建会话。`WorkspaceBench/MixedBench.swift` 增补样本与分位数，输出指令使用临时主目录。未新增记录搜索词、路径、按键或命令的日志。
- **回归**　最终 `Scripts/test.sh` 十一组均通过。Swift Testing 按脚本顺序报告 Core 24、Accounts 30、OpenAI 25、Claude 17、Cursor 12、Antigravity 7、Git 26、Reader 9、Project 72、Terminal 25、SSH 13 项。覆盖 `OpenListTests` 快捷键唯一性和移除确认、`WindowTests` 原 PTY 100 轮、`RegionTests` 三处联动、`PanelNavigationTests` 12 标签、`WorkbenchTests` 极窄标题和焦点、阅读区、账号过期及 SSH 中断。`Scripts/check-layout-v2.sh` 双向互读 1 / 4 种、`node docs/prototypes/window-redesign.test.mjs` 21 项及 `git diff --check HEAD` 均通过。见 `.build/ux-b6/{all-final,compat-final}.log`。
- **回退复核**　另从 ab93c6c 和候选版提取原样的 `ProjectView`、`ProjectRecord`，配合同版 `AppPaths.swift` 与新版 `RecentFile` 编译独立读写器。使用临时 v1 `projects.json`，新版读旧版、旧版读新版均保留路径、时间、信任、展开目录和视图。新版能读回最近文件第 5 行，旧版再保存后该可选字段消失。见 `.build/ux-b6/project-roundtrip.log`。
- **适用性**　默认未启用 `WORKSPACE_TEST_KEYCHAIN`（真实钥匙串读写）、`WORKSPACE_TEST_LOCAL`（已有登录额度）和 `WORKSPACE_SSH_PYTHON`（独立密码端点）。已跑合成账号、隔离未登录 CLI 和受控本地 SSH 用例。项目切换、查找生命周期、正文和路径四项负载在 Release 单跑通过，见 `search-final.log`。真实账号、连外 SSH、真实冷启动、屏幕帧率、系统输入法与旁白没有离屏通过结论。命令行工具报告未找到两个备用链接搜索目录，所有目标完成链接。
- **出包**　`Scripts/build-app.sh dist/ux-phase-7` 输出本机试用包 `/Users/roderick/gitlocal/dlyqs/workspace/dist/ux-phase-7/Workspace.app`。0.1.0（1），arm64，本机 Workspace Local Signing，`codesign --verify --deep --strict --verbose=2` 通过，含 SSHAskPass。主程序 SHA-256 `8187d8ae220970989904531698e58e832561a208ecf680a4e718daae258cb6c1`。原来的 `dist`、`preview`、`signed`、`ux-phase-3` 四个包主程序校验值不变，见 `.build/ux-b6/{build-app,signature}.log`。未修改签名配置，未启动图形应用，未提交或发布。试用前退出旧版并备份项目和布局，回退时先另存试用数据。

- **实测结果**　[完整同机记录和命令](./ux-review/phase7-benchmarks.md)。最终 Release 复测双 Shift 输入框 P95 14.73 ms，五万路径首批 42.60 ms，100 MiB 正文首批 66.07 ms，取消到扫描退出最长 4.92 ms，旧结果覆盖为 0。交替开关 120 次，预热后的物理内存增幅从 4.1 降到 0.5 MiB。项目面板两轮对照和最终复测的热态 P95 均低于 8 ms，候选版响应者不符为 0。三轮标签切换含位图 P95 最高 18.12 ms，B4 的首次显示尖峰未再现，本次首次仍有 121.33 ms。启动子进程至本地 shell 首次输出 P95 最高 121.70 ms，四路输出 60 秒回显到缓冲区 P95 9.96 ms，五分钟空闲单核 CPU 0.018%、36.1 MiB。无位图混合负载复测稳态 153.4 MiB，终端预热后再开关 100 次无子进程或描述符增加。
- **待真机确认**　两轮重排加 CPU 位图 P95 为 20.17 / 20.79 ms，略高于 20 ms 的屏幕目标。带位图补测的物理内存一度达 513.8 MiB，之后降至 282.0 MiB。大样本查找关闭后进程内存也未立即回到基线。超大 Markdown 完整排版仍可能停顿。离屏结果无法确认屏幕流畅度和实际内存。下一步按 Phase 8 做同任务对照和一次日用，未获认可前不作整体验收。

### Phase 8

**用户在自己的 Mac 上验证，助手核对结果。** 使用同一份脱敏仓库的两份副本、同分支和相同窗口尺寸，按相同顺序预先打开两份同名文件。旧版、候选版分别完成下表。可用 WebStorm 同版本同键位设置对照前两项的文件名、排序、位置和操作步数，不要求各产品的窗口模型相同。记录版本、步骤数、耗时、错投和需要重找的位置。用户可只提供文字或脱敏截屏、录屏。没有证据的格子保留待验。

| 试用任务 | 必须观察到 |
| --- | --- |
| 在项目终端运行持续输出的程序，双击 Shift 查最近文件，再搜同名文件的相对路径 | 空输入选中最近文件，指定路径首项正确，正常路径只需双击 Shift、输入、回车。取消时直接接着输入，不产生多余终端字符。 |
| 从同名文件跳到指定行，再前进、后退 | 打开在原面板，位置正确，返回无需重搜。中文组字、选字和 Shift 切输入法无误触，组合键不被吞。 |
| 选择三处同显，检查差异，回到终端 | 在默认窗口看见三处，连续 10 次只需一次快捷键切回，PID、变更选择和草稿保持，输入发送错误为 0。 |
| 将项目面板缩至 420 pt 后恢复，切换标签并重启 | 焦点始终可辨，比例恢复。重启还原布局和最近文件，SSH 不自动连接。全屏、外接屏若可用、深浅色和旁白分别记录。 |
| 12 标签中寻找指定面板，再回到原处 | 不逐页试错，不新建会话。与旧版比较定位次数和耗时。 |

再用候选版完成一次日常项目工作，记录仍迫使你切回其他工具的步骤、原因和频率。若因本计划覆盖的查找、同屏或返回失败而中断，重开责任阶段。需要编辑或语义导航等已排除能力则列为后续决策。以所有必需检查通过和用户明确认可作为整体验收条件。

#### B6 · Phase 8 验收记录 · 2026-12-26

- **核对结果**　已核对 [Phase 7](#phase-7) 候选包 `8187d8ae2209`、[试用前备份与回退步骤](./acceptance.md#体验升级候选版)、五项任务、日用反馈模板和 [架构说明](./overview.md#焦点反馈与恢复)。本阶段没有改动运行路径。旧版与候选版的五项真机记录均为待验，未收到对应构建的日用结果或明确认可。助手未启动图形应用、执行界面自动化或操作用户数据。工程证据不能代替实际试用，整体尚未验收。
- **恢复条件**　请用户在这台 Mac 上按清单试用，回复[文字记录](./acceptance.md#可直接回复的记录)或脱敏图、视频。收到结果或可复现问题后，在本批核对授权、工作区和构建标识，复核已提供证据，补记待验项。若查找、同屏或返回失败，重开责任阶段并在修复后重验。五项任务、一次日用及所有必需检查通过且用户明确认可，才完成整体验收。保留 `auto` 全程授权与 B6 唯一写入者，在此等待用户反馈。

## 执行规则

以下规则足够手动执行。计划写成后的明确授权才生效，评审、引用示例和旧计划的自动设置均不启动执行。

1. **选择**　每次开始及恢复先读本计划、用户最新授权、状态、硬前置、人工关口及交付限制。有接力时先核对当前所有者和批次。复核阻塞，已解阻项恢复 `in_progress`。范围内按表序优先未完成的 `in_progress`，再选 `pending`，跳过已完成项。先更新主表为 `in_progress` 再动代码。
2. **手动**　“继续”或 `continue` 按保存的模式执行。`manual` 只完成一个可做阶段，记录并停止。“执行 Phase 5”或 `execute Phase 5` 一类点名命令优先级最高，即便自动执行中也只做该阶段，须满足前置。记录范围外例外，不派工、不接力，停下并保留原设置，除非用户明确更改。
3. **连续**　“完成所有剩余阶段”保存 `auto`，两端均为 `none`。“自动做到第 3 阶段”保存 `auto_until`，起止均包含，省略起点取当前阶段。按数量时以表序换算 ID，计入未完成的当前阶段。普通连续执行不自动启用接力。
4. **更改授权**　校验已评审范围、起止 ID、顺序、依赖和人工关口。无效或歧义则不改设置，只询问冲突点。有效时先记录用户原话、模式和边界再开始。撤回或调整立即生效，恢复手动清空两端并关闭接力。连续执行不扩大范围，不授予新访问权、破坏性操作、部署或对外发布。
5. **高效执行**　评审后明确说“高效执行”“用高效执行模式执行”或 `run efficiently`，即连续执行到授权终点并在当前工作区、当前分支自动接力。“高效执行到 Phase 3”含第 3 阶段，“高效执行整个计划”用 `auto`，未指定则沿用有效范围，否则全部剩余。每批自适应选 1–3 个未完成顶层阶段，Codex 激活时还剩至少两个则至少留一个给后继。每批开工前固定 ID，跨批不改变全局终点。只在此模式启用时按下方资料登记授权、路径、分支、批次及所有者。
6. **调整与回归**　证据改变方案时只修订相关剩余工作。确需拆分时保留原 ID，先更新主表、细节、检查和排期，父阶段终点含最后子项，点名子项只到该项。共享行为变化须回归相关检查，失败记录并重开责任项。超范围修复先报告等授权。
7. **验证与记录**　必需检查通过才可 `completed`。每阶段更新主表实际产出，在对应小节记改动、文件、证据、跳过项、偏差、风险和下一步。检查 `docs/overview.md`，仅在结构或关键路径变化及项目要求时更新。依赖、资源、接口或工期变化时重算后续排期，不改固定批次和终点。
8. **阻塞**　证据尚未用到时保持待验。缺必要决策、许可、数据或范围内无法修复时记 `blocked`、证据与准确恢复条件，保留未撤销的模式和范围。先完成已授权且可独立进行的工作，到必需依赖处停。用户实测只在最终验收时必需。
9. **停止与接力**　自动模式在本批内不停问。无接力直接到全局终点。有接力时每批验证后先检查全局终点，未到则持久化进度、证据和下一批，按协议换新上下文，交接失败保存恢复点并停止。只允许当前所有者写入。到终点禁止再建后继。`auto` 完成后保留模式。`auto_until` 即使终点项早已完成，也须检查截至终点的所有必需项和交付，全部通过才记录达界并恢复手动。
10. **报告**　每次停止或交接在实际交付工作区逐项对照目标，报告成果、关键检查、阻塞和停止点，区分阶段进度、已交付内容和整体验收。失败、未测或不支持的要求不能判为整体通过。只读恢复时简报下一步、限制与验证方法，链接相应阶段。

高效执行激活前读[指定工作流](/Users/roderick/gitlocal/dlyqs/dev-workflow-skill/SKILL.md)、[高效执行](/Users/roderick/gitlocal/dlyqs/dev-workflow-skill/references/efficient-execution.md)和[会话接力](/Users/roderick/gitlocal/dlyqs/dev-workflow-skill/references/conversation-relay.md)。Claude Code 另读[专用交接](/Users/roderick/gitlocal/dlyqs/dev-workflow-skill/references/claude-code-relay.md)。仅显式采用独立工作树时读[交付回收](/Users/roderick/gitlocal/dlyqs/dev-workflow-skill/references/worktree-return.md)。协议核对见[行为用例](/Users/roderick/gitlocal/dlyqs/dev-workflow-skill/references/relay-behavior-cases.md)。本计划绝对路径为 `/Users/roderick/gitlocal/dlyqs/workspace/docs/ux-plan.md`，启用接力时才创建同目录的 `ux-plan-relay.md`。
