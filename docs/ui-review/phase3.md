# Phase 3 · Git 审阅试用版

[打开本机试用包](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p3/Workspace.app) · [窗口切换](./phase2.md) · [阶段目标](../ui-plan.md#phase-3)

## 三分钟试用

先退出其他 Workspace 版本。候选包与旧版可能共用布局和项目记录。可用已有的本地测试项目，试读无需提交、切分支或推送。

1. **连看三个文件**　在终端留半行输入，点另一个已打开项目旁的变更数，再按两次 ↓。核对每次选中的路径和版本。左栏可按路径或改名前的名字筛选。分组全选只影响匹配项，底部提交数仍统计整个项目的勾选。
2. **看一处改动**　在多段差异上方按「下一处改动」。点击旧行号读旧版，点「返回差异」或按 ⌘[ 回到原处。工作区新行会在文件区定位，同样用 ⌘[ 返回。差异区宽度至少 720 pt 时可选「左右对照」，缩窄自动回到统一差异。
3. **对照一次合并**　在「日志」按分支、作者或提交说明筛选，选择一条合并提交，切换父提交再选文件。路径旁显示两个提交的短编号。返回「变更」确认工作区选择仍在，按 ⌥⌘P 回原终端继续输入。也可用 ⌘P 试用本版包含的窗口切换改动。

退回时退出候选，再打开[首包](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p1/Workspace.app)或[原版](/Users/roderick/gitlocal/dlyqs/workspace/dist/Workspace.app)。切换版本不会撤销 Git 操作，已退出进程不会恢复。独立临时签名可能需要重新授权。此包仅供本机试用。

## 离屏实图

合成项目有 2 项未暂存、1 项已暂存。以下是同一次审阅的 Git 区域，单位 pt，图片按 2× 导出。离屏窗口没有前台焦点，控件色彩与实际使用可能不同。

| 画面 | 核对内容 |
| --- | --- |
| [1100 浅色统一差异](phase3/unified.png) | 两组文件、筛选、版本方向、词级高亮与区块按钮 |
| [1100 深色左右对照](phase3/columns.png) | 修改行对齐，新增行左侧留空，后续行号分开计数 |
| [旧版源码](phase3/source.png) | 删除行跳到暂存版第 15 行，标明只读、对象编号和返回入口 |
| [420 窄窗](phase3/narrow.png) | 返回第 2 个区块，切换文件与切换区块各有按钮 |

## 版本与位置

| 点哪一行 | 读取来源 |
| --- | --- |
| 未暂存的旧行和新行 | 暂存区对象与工作区文件 |
| 已暂存的旧行和新行 | HEAD 对象与暂存区对象。初始提交前没有旧版 |
| 未跟踪的新行 | 工作区文件 |
| 提交记录的旧行和新行 | 指定父提交与所选提交。重命名的旧行显示原路径 |

工作区跳转复核路径、文件身份和行文本。旧版和暂存版使用同次差异的完整 Git 对象编号，不把旧行号套进当前文件。对象缺失、内容不符、非 UTF-8、二进制或超过 10 MiB 时明确提示。工作区文件沿用项目范围、固定面板和符号链接限制。源码临时查看不写入最近文件。

默认先读 1 MiB 或 1.2 万行，手动「加载更多」最多 64 MiB 或 12 万行，超限只显示完整行。单行超长会有省略提示。连续替换最多 256 行、单行不超过 512 字节、两行合计不超过 96 个词元时尝试词级高亮，每份差异最多尝试 2048 对，其他情况保留行级底色。刷新在原位置附近 256 行内寻找同类同文行，重复行取最近候选，无法确认时保留可用行号。外部大幅重排仍可能需要重新定位。

## 验证

[审阅用例](../../Packages/WorkspaceKit/Tests/ProjectTests/GitReviewTests.swift) · [Git 读取](../../Packages/WorkspaceKit/Tests/GitTests/ReadTests.swift) · [差异首屏](../../Packages/WorkspaceKit/Tests/ProjectTests/ReviewBenchmark.swift) · [大仓库](../../Packages/WorkspaceKit/Sources/WorkspaceBench/GitBench.swift)

- 四组 Debug 回归通过。CoreTests 24、GitTests 26、ProjectTests 87、TerminalTests 27，含 7 个默认跳过项。首屏基准另跑 Release。未启用真实钥匙串，项目切换、整窗离屏、文件、正文和搜索生命周期基准留给后续整体验证。
- 验证了 1 次进入加 2 次向下、50 次连续选取后最后一个文件的正文和行号、部分暂存、合并的第二父提交、分支与作者限制下按编号查找、空仓库、仓库失效、删除、改名、二进制、超长行、截断与取消。两栏相互滚动后从旧源码返回原行，外部插入新行时保留原阅读内容。
- 右键定位回归曾因系统生成菜单时的视口变化取错行，已改为先取文档坐标。离屏检查发现筛选框挤占列表，已将筛选行限定在 34 pt。两项修正均已复验。

### Release 性能

[两轮明细](phase3/timing.md)包含首次、样本数、P50、P95、最长用时及开始时负载。原版从 `207b729` 解出，增加同一份差异计时用例和大仓库采样字段。原版与候选均在同机使用已有系统缓存，顺序为原版、候选、候选、原版。

每轮已有工作树状态，重建 30 个面板和离屏容器。每个面板先选 A，再选 B，各 100 行删除、100 行增加和 1 行区块标题。测到正确正文完成 820 × 540 pt 离屏绘制，逐个核对文件和行数。文件选中反馈只计同步调用。进入时如果变更数还没就绪，入口不可点击，本组没有计入等待状态的时间。另用 10 万提交、约 5 万文件测状态和带引用的首 100 条日志。两组各自计时，未相加推算完整任务耗时。

| P95，毫秒 | 差异首次 | 热态 | 工作树状态 | 首 100 条日志 |
| --- | ---: | ---: | ---: | ---: |
| ① 原版 | 42.58 | 32.15 | 176.84 | 19.94 |
| ① 候选 | 37.84 | 36.87 | 292.99 | 19.46 |
| ② 候选 | 52.04 | 46.42 | 184.59 | 19.69 |
| ② 原版 | 44.06 | 36.76 | 289.48 | 16.91 |
| 预算 | 150 | 80 | 500 | 150 |

两轮各项都在预算内。热态中位数比原版增加 4.79 / 4.18 ms，P95 增加约 15% / 26%。工作树状态第一轮慢约 66%，第二轮快约 36%。没有同项连续两轮 P95 慢过 20%，Phase 7 复测两项波动和首次进入的总用时。离屏绘制不能证明真机的帧率或任务用时改善。

### 复测

使用已缓存依赖，在仓库根目录的新隔离环境内运行。下列命令只做本地验证，签名和打包使用单独目录。大仓库基准会在临时目录创建并移除合成工作树。未启动图形应用，未操作用户数据、真实钥匙串、账号、生产 SSH 或外部远端。

```bash
sandbox=$(mktemp -d)
export HOME="$sandbox" CFFIXED_USER_HOME="$sandbox" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export WORKSPACE_SIGNING_DIR="$sandbox/sign" WORKSPACE_SIGN_IDENTITY=-
unset WORKSPACE_TEST_KEYCHAIN
source Scripts/swiftpm-env.sh
pkg=Packages/WorkspaceKit
plugins="$(dirname "$(dirname "$(xcrun --find swiftc)")")/lib/swift/host/plugins/testing"
Scripts/test.sh CoreTests GitTests ProjectTests TerminalTests
mkdir "$sandbox/images"
WORKSPACE_REVIEW_IMAGES="$sandbox/images" swift test --package-path "$pkg" -c release -Xswiftc -plugin-path -Xswiftc "$plugins" --filter ProjectTests.GitReview
WORKSPACE_DIFF_BENCH=1 swift test --skip-build --package-path "$pkg" -c release --filter ProjectTests.ReviewBenchmark
"$pkg/.build/release/WorkspaceBench" git
```

对照组在新临时目录中解出 `git archive 207b729 Packages/WorkspaceKit`，仅复制上面链接的两个计时文件，使用相同构建选项。正式采样在编译结束后直接用工具链的 `swiftpm-testing-helper` 运行 Release 测试包，先计差异，再运行同一版 `WorkspaceBench git`。两版都使用 Swift 6.4.2 与 macOS 27.2.1。真机点击、中文输入法、触控板、旁白及 WebStorm 对照留在 Phase 8。

### 签名与源码

- 2026-12-26 在全新目录运行 `Scripts/build-app.sh dist/ui-p3`，交付 [Workspace 0.1.0 (1)](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p3/Workspace.app)，arm64，最低系统 macOS 15。隔离目录下使用本地 ad hoc 签名，`codesign --verify --deep --strict --verbose=2 dist/ui-p3/Workspace.app` 通过，包含 SSHAskPass。链接器仍报告备用搜索路径不存在，未影响本机构建。没有安装、发布或公证。
- 主程序 SHA-256 为 `7bce095b1e7e79b46d5db77bb6453e6c50c924314ca8792881da264d59c26ba1`。六个已有版本主程序和首包补丁摘要在打包前后均相同。
- 基线 main 的 `2dfa280f92118e85b8042db972cf2dc78e61c605`。[累计源码与测试差异](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p3/source.patch)含 46 份文件，含未跟踪的 Swift 文件与互读脚本，`git apply --reverse --check` 核对通过。补丁 SHA-256 为 `4fddb9a1789d9122c3c8f7c965b85a2052a0769902937363cdce85e91235870c`。
- [沿用首包算法](phase1.md#首包记录)，构建输入 SHA-256 为 `eb5932582c1cfe0038174f33e46ca0b07ae24de30677f61de5107cc642a6b252`。已核对新增文本、PNG 完整性和 `git diff --check HEAD`。
