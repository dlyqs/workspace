# Phase 1 · 终端与项目变更往返

[阶段计划](../ui-plan.md#phase-1) · [本机试用包](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p1/Workspace.app) · [离屏与交互夹具](../../Packages/WorkspaceKit/Tests/ProjectTests/WorkspaceReviewTests.swift)

## 三步试用

1. 退出其他版本，打开上面的 Workspace。窗口调到约 1280 pt 宽，在同一窗口打开一个有本地改动的可信项目和一个终端标签。可以用新标签页 ⌘T 选择已有目录或终端。没有可恢复布局时，启动页下方的终端可直接输入。
2. 在终端输入半行 `echo hel`，先别回车。点左侧项目行旁的变更数字，核对所选文件和比较版本。按 ↓ / ↑ 连看其他文件，观察底部「准备提交」的数量。试读无需改勾选或实际提交。
3. 按 ⌥⌘P 回到刚才的终端，续写 `lo` 并回车，应得到 `hello`。也可缩窄到 640 pt，用标题左侧的侧栏按钮再试。点名称回到该面板原位置，点数字直达 Git。

**退回**　退出候选，再打开[原版](/Users/roderick/gitlocal/dlyqs/workspace/dist/Workspace.app)或原先使用的[上轮试用版](/Users/roderick/gitlocal/dlyqs/workspace/dist/ux-phase-7/Workspace.app)。独立目录仍可能共用本机数据。切换版本不会撤销 Git 操作或恢复已退出进程。首包使用本地临时签名，重新构建可能需要重新授权。

## 同尺寸对照

合成 Atlas 在 `feat/routes` 有两项未暂存、一项已暂存，`Route.swift` 有两段差异。Harbor 是另一个标签。使用相同字体、浅色外观，窗口高 800 pt，2× 位图包含系统标题栏。每个场景都导出了 1280、1100、640、884、1440 pt 五张图，以下选取六组原始 PNG。离屏时窗口不在前台，按钮会变灰，终端首屏也可能尚未绘出提示符。实际输入另由受控 PTY 验证。

| 场景 | 基线 | 试用版 | 看哪里 |
| --- | --- | --- | --- |
| 无最近项目，640 | [之前](phase1/before-empty-640.png) | [之后](phase1/after-empty-640.png) | 打开项目、拖入提示、收起入口与同一个终端 |
| 有最近项目，1280 | [之前](phase1/before-recent-1280.png) | [之后](phase1/after-recent-1280.png) | 直接选 Atlas 或 Harbor，不扫描目录 |
| 恢复单终端，1280 | [之前](phase1/before-terminal-1280.png) | [之后](phase1/after-terminal-1280.png) | 保留终端，顶部合并标题与全局操作，左边列出标签 |
| 恢复三处同显，1100 | [之前](phase1/before-triple-1100.png) | [之后](phase1/after-triple-1100.png) | 侧栏改为覆盖，保留文件、Git 和底部终端 |
| 审阅，1280 | [之前](phase1/before-review-1280.png) | [之后](phase1/after-review-1280.png) | 窗口侧栏 212 pt，分支和工具移到顶部，差异列表与收起的提交表单共用一列 |
| 审阅，640 | [之前](phase1/before-review-640.png) | [之后](phase1/after-review-640.png) | 紧凑工具菜单，保留选中标记、比较方向和返回入口，长行可横向阅读 |

基线从 Harbor 找一个上次停在文件区的 Atlas，需要先切标签、选 Git，必要时再选变更。新入口直接点击可用数字，失效选择依次回退到冲突、未暂存、已暂存和未跟踪。固定在其他工具时另开 Git 标签。未载入或未信任的项目没有可点击计数。回到终端沿用 ⌥⌘P。这里描述了可执行的操作路径，用户耗时留给真机对照。

## 功能与兼容

- 无布局且无打开目标时才挂启动页。验证了第一响应者、隐藏前后的同一终端、失效路径、重新启动偏好、已保存窗口不显示启动页、打开新目录默认文件区和延迟创建终端。窗口偏好不写入布局 v2。
- 从实际侧栏按钮触发目标动作，校验从未载入、未信任、干净、修改、恢复干净到仓库丢失的状态。另测部分暂存的四条记录只计三条路径。读差异及上下移动保留提交勾选和草稿。
- 100 次完整往返逐次断言活动面板、选择、第一响应者、同一 PTY 状态及内容实例数。原进程在 `read` 中保留半行，返回后通过首响应者输入 X，核对拼接结果。另一组跨项目计时在前台运行本地 sleep 并保留待输入文本。窗口宽度变化时核对固定、覆盖和恢复回差。
- `Scripts/check-layout-v2.sh` 对 1、4 面板样本通过。[双向互读脚本](../../Scripts/check-ui-compatibility.sh) 编译旧版和当前的读写器，各自验证对方的文件并重存回读。比较整个窗口布局、标签与面板 ID、比例、项目记录和最近行。样本含两个标签、三个面板，SSH 仅有描述符。

## Release 切换计时

macOS 27.2.1、arm64、Swift 6.4.2、交流供电，同机顺序执行，沿用系统缓存。基线采用业务代码与 207b729 相同的 2dfa280，修改业务代码前保留 Release 测试及基准二进制。计时夹具只加入样本名称和 `reviewSurfaces` 所在的首个扩展，不回移新实现。AppKit 离屏测量不包含显示器呈现，不能推断刷新率或主观流畅度。

下列为热态 P95，单位 ms。[两轮明细](phase1/switching.md)保留首次、样本数、P50、P95、最大值与启动负载。每轮单视图和三处同显分别 100 次，项目内命令轮换文件、Git、终端，计至窗口排版且第一响应者正确。标准跨标签 `WorkspaceBench tabs` 每轮 300 次，测三组双面板的内容视图。额外的 1440 pt 样本每轮 100 次，测已就绪的 Atlas 差异与 Harbor 终端之间切换，验证目标、焦点和进程，并绘制含标题栏的整窗。加载新差异所需 I/O 不包含在热切换中。

| 顺序 | 单视图 | 三处同显 | 标准排版 | 标准含绘制 | 1440 排版 | 1440 含绘制 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| ① 候选 | 6.23 | 5.67 | 1.15 | 16.57 | 1.90 | 19.42 |
| ① 基线 | 6.32 | 5.83 | 1.21 | 16.59 | 2.00 | 53.28 |
| ② 基线 | 6.08 | 5.95 | 1.20 | 16.81 | 1.50 | 51.05 |
| ② 候选 | 5.32 | 5.05 | 1.15 | 16.61 | 1.91 | 18.62 |

所有切换 P95 均在 10 / 8 / 25 ms 预算内。候选的两种项目布局均零焦点错误，跨项目夹具也没有错投、缺样或 PID 变化。标准基准只测用时，未单独计误投。首次显示的标准样本每轮仅 3 个，候选最慢 108.78 ms。热切换含绘制的最长单次达 73.69 ms，不能据此断言每帧流畅。

调试时 1440 pt 整窗 P95 曾达到 25.90 ms。分开测量后发现，工具栏切项目会重新测量、改写控件，侧栏选中还会改字号权重并重排。改用可读的项目工具按钮、复用上个面板的标题控件并在隐藏时释放绑定，仅改变行的颜色与焦点条。中间版本两轮纯排版 P95 为 3.30 / 3.12 ms，修正后为 1.90 / 1.91 ms。最终第二轮仍比旧版慢约 0.41 ms，第一轮快约 0.10 ms。两轮整窗绘制长尾均缩短，绘制中位数则比基线增加约 2–4 ms，需在完整回归里继续观察。

## 复测与边界

在仓库根目录的同一隔离 shell 内运行。首次复现旧代码时，另在新临时目录解出 `git archive 207b729 Packages/WorkspaceKit`，只给 `Fixture` 加可选项目名并复制 `WorkspaceReviewTests.swift` 的首个扩展，保留旧 App 入口。两轮重建相同合成数据并交换新旧顺序。仅基准与截图需要启用对应环境开关。打包目录必须是全新路径。

```bash
source Scripts/swiftpm-env.sh
sandbox=$(mktemp -d)
export HOME="$sandbox" CFFIXED_USER_HOME="$sandbox" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export WORKSPACE_SIGNING_DIR="$sandbox/sign" WORKSPACE_SIGN_IDENTITY=-
unset WORKSPACE_TEST_KEYCHAIN
mkdir "$sandbox/screens"
printf 'PROMPT="%%1~ ❯ "\n' > "$sandbox/.zshrc"
pkg=Packages/WorkspaceKit
plugins="$(dirname "$(dirname "$(xcrun --find swiftc)")")/lib/swift/host/plugins/testing"
Scripts/test.sh CoreTests ProjectTests TerminalTests GitTests
Scripts/check-layout-v2.sh
Scripts/check-ui-compatibility.sh
WORKSPACE_PANEL_BENCH=1 WORKSPACE_UI_REVIEW="$sandbox/screens" swift test -c release --package-path "$pkg" -Xswiftc -plugin-path -Xswiftc "$plugins" --filter 'ProjectTests.(ProjectWindows/projectSwitchBenchmark|OpenList/reviewSurfaces)'
"$pkg/.build/release/WorkspaceBench" tabs
git diff --check HEAD
```

- 默认四组回归未启用真实钥匙串用例 `backgroundReadNeverPrompts`。五项可选项目测试中，区域切换和本轮离屏测试在 Release 单独执行，文件查找、正文查找和搜索生命周期待后续批次。
- 首包保留原有切换浮层和 Git 写入保护。更完整的跨窗定位、字内差异及提交前检查在后续阶段。尚未验证其他 macOS 版本、真实全屏、拖动手感、中文输入法、旁白和用户偏好。完整首次场景各 30 轮、压力与空闲测量归 Phase 7。与 WebStorm 的比较和日用结论必须由 Phase 8 的用户证据决定。
- 全程通过命令行、本地隔离样本和离屏容器验证。未启动图形应用、安装、发布、提交工作区、备份或操作日用数据。未用真实钥匙串、账号、生产 SSH 或远端。

## 首包记录

- `Scripts/test.sh CoreTests ProjectTests TerminalTests GitTests` 四组通过，Swift Testing 各组报告 24、76、25、26 项，含上文列出的 6 个默认跳过项。新增用例还逐次检查了复用的全局标题栏是否指向真实目标。两套布局互读脚本复跑通过。
- 构建起点为 main 的 `2dfa280f92118e85b8042db972cf2dc78e61c605`。保留[首包源码与测试差异](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p1/source.patch)，包括未跟踪的 Swift 文件和双向互读脚本。共 28 份文件，`git apply --reverse --check` 核对通过。差异 SHA-256 为 `bf32c0b7d487fa415e64ae6ea7c0ec42a55a04afdb86c395d79ba81073b60e2e`。
- 构建输入摘要为 `2fb4f76a9a722b0b73f5e27a4cd022618e219fc8a7dca04e98f5427283274026`。下面的命令对工作树中的源码、资源、包清单、依赖锁及构建脚本计算摘要。

```bash
git ls-files -co --exclude-standard -z -- Packages/WorkspaceKit/Sources Scripts/build-app.sh Packages/WorkspaceKit/Package.swift Packages/WorkspaceKit/Package.resolved Assets | xargs -0 shasum -a 256 | LC_ALL=C sort | shasum -a 256
```

`Scripts/build-app.sh dist/ui-p1` 生成 Workspace 0.1.0 (1)，arm64，最低系统 macOS 15。独立路径为 `dist/ui-p1/Workspace.app`。使用隔离目录与本地 ad hoc 签名，`codesign --verify --deep --strict --verbose=2` 通过，包含 SSHAskPass。主程序 SHA-256 为 `95c8d347e19685694559aa04c702397e3464c9fc78c68b694dd7f3fdc11a8207`。打包前后 5 个已有版本的主程序摘要一致。命令行工具链接时报告找不到备用 Frameworks 搜索路径，构建、测试和签名校验成功。没有发布签名或公证。

`git diff --check HEAD` 通过。另检查全部新增文本的空白与冲突标记、说明链接及 12 份原始 PNG 的尺寸和校验码。
