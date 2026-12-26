# 搜索与阅读

[界面计划](../ui-plan.md#phase-5) · [性能对照](./phase5/timing.md) · [维护约定](../overview.md#关键数据流)

改动保存在 main 的交付工作区，随 Phase 7 候选包提供。现有首包和审阅包均未包含这一批。

## 在候选包上试用

1. 在项目中按 ⌘P。输入一个同时出现在文件名和正文中的词，点「文件」或按 ⌥⌘O。上方显示项目根目录，悬停可看全路径。用 ↑↓ 区分同名文件，试试在文件名后加 `:行号`。Esc 取消，原来的文件、阅读历史和终端输入仍在。
2. 按 ⇧⌘F 切换到正文，展开「筛选」试目录或扩展名。看命中前后文，↩ 到该行，⌘[ 返回原位置。结果仍可用 ⇧⌘F 重开。固定面板先看下方的打开位置，也可按 ⌘↩ 直接另开文件标签页。⌘F 查当前内容。
3. 在 Markdown 中用 ⇧⌘J 定位到文件树，用 ⇧⌘M 切换阅读、源码和对照。试着调整面板宽度，再用外部编辑器在正在读的段落前插入几行，保存后核对位置。

## 离屏对照

输入为临时项目，路径中的随机目录来自隔离样本。下图只验证排版、命中和选中状态。实际键盘、鼠标、系统输入法与屏幕呈现仍需在 Phase 8 验证。

| 同一查询，选中第 60 行 | |
| --- | --- |
| 原版 700 × 548 pt，筛选常驻 | 本轮 680 × 520 pt，默认收起筛选 |
| ![原版正文查找](./phase5/before.png) | ![新版正文查找](./phase5/text.png) |
| 同名文件和临时预览 | 展开正文筛选 |
| ![文件名搜索](./phase5/files.png) | ![目录和忽略规则](./phase5/filters.png) |

## 验证范围

- [范围切换](../../Packages/WorkspaceKit/Tests/ProjectTests/SearchScopeTests.swift)覆盖分段按钮、快捷键、查询传递、原位置和最近记录不变、正文另开并保留命中、无项目提示、中文和 CRLF。默认不读空查询的最近文件。查找结果不写入持久历史，确认打开才记录位置。
- [文件](../../Packages/WorkspaceKit/Tests/ProjectTests/FileSearchTests.swift)和[正文](../../Packages/WorkspaceKit/Tests/ProjectTests/TextSearchTests.swift)覆盖无匹配、忽略项、无权读取、链接、删除、超长行、重定位、分页、过期任务和固定面板。预览首行取前 64 KiB，指定行最多读 10 MiB，只显示邻近的短片段。确认时按原有路径保护重新读取。正文的长行优先保留命中附近。
- [阅读位置](../../Packages/WorkspaceKit/Tests/ProjectTests/ReadingHistoryTests.swift)及[Markdown 面板](../../Packages/WorkspaceKit/Tests/ProjectTests/MarkdownTests.swift)核验后退、前进、目录树临时查看、链接去向、外部保存和视图切换。项目外链接仍需确认，远程图片不自动加载。
- [阅读器](../../Packages/WorkspaceKit/Tests/ReaderTests/ReaderTests.swift)核验分批拼接、链接属性跨段、取消、延迟跳转、宽度变化、局部图片和深层嵌套。超过 16 KiB 的代码块按原有换行分批着色，长表格每 100 行独立交付。单行超过分批长度时保留整行，未为每一种极端单行输入证明性能上限。
- 初版分段存储在短文档中使标题定位偏前两行。已恢复 128 KiB 以内的原生连续排版，重跑原有严格断言。长文档仍按可见区域排版，标题定位允许的误差沿用原测试标准。外部改动后优先找能唯一匹配的原行，重名或内容变化时按标题和偏移尽量恢复。

## 2026-12-26 实测结果

- Release 两组回归均通过。ProjectTests 报告 99 项，ReaderTests 12 项，合计 111 项中 6 项默认跳过。文件、正文和反复开关三个专项另启独立进程，交换顺序对照原版。其余为项目切换、首次绘制与 Git 审阅专项，留给整体验证。构建有工具链备用搜索路径警告，离屏阅读测试输出多条 AppKit 颜色空间诊断，未出现测试失败。颜色与对比度另查。
- 5 万条路径的热态输入在初测中连续两轮退化超过 20%，已将无最近记录时的默认列表排版移到获得焦点后。新增用例验证立即输入时旧列表不会覆盖结果，等待时仍能看到默认列表。修正后两轮热态输入 P95 为 16.51 / 18.61 ms，查询为 42.74 / 43.09 ms。单列的新进程首次输入为 43.70 / 50.04 ms，首次路径为 61.08 / 68.14 ms。首次明显慢于热态，Phase 7 需复核。
- 100 MiB 正文首批 P95 为 65.36 / 65.62 ms。取消至旧扫描退出 P95 为 4.91 / 6.03 ms。两轮各 120 次开关后，存活的模型、浮层、输入框均为 0。第 20 次到第 120 次的物理内存由 33.8 增至 34.0 / 34.1 MiB，堆在用量稳定于 14.5 MiB。5 万文件独立查询的进程峰值约 71 MiB，高于原版。
- 1 MiB 阅读和 10 MiB 源码首屏 P95 分别为 163 / 118 ms 和 74 / 79 ms。45,000 行代码先延迟跳转，再连续定位和改宽度，7 个检查点的误差均为 0 行。单个 1 MiB 代码块的首屏后最长主线程占用由 262 / 270 ms 降至 1 / 1 ms，10 MiB 阅读由 173 / 175 ms 降至 8 / 38 ms。计时只覆盖首屏至内容送达之间的调度间隔。另一次开发中带探针的 10 MiB 阅读记录到 94 ms，忙时仍需复测。
- 万行表格首屏更早，但全部送达的中位数由 239 / 265 ms 增至 519 / 506 ms。分批交付把部分排版移到首屏以后。整组阅读后的进程内存由 622 / 694 MiB 增至 819 / 816 MiB，包含极大样本和位图。Phase 7 需同时复核完整阅读时间、不绘制位图的内存、关闭后的回落和混合负载。两轮明细、首次与缺样见[计时表](./phase5/timing.md)。

## 命令行复测

在仓库根目录使用缓存依赖和新的隔离主目录。用本机编译工具链提供的 Swift Testing 插件。下列命令不会安装或启动工作台。

```bash
root=$(mktemp -d)
mkdir -p "$root/home" "$root/images"
export HOME="$root/home" CFFIXED_USER_HOME="$root/home" GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
export WORKSPACE_SIGNING_DIR="$root/home/sign" WORKSPACE_SIGN_IDENTITY=-
unset WORKSPACE_TEST_KEYCHAIN
source Scripts/swiftpm-env.sh
p=Packages/WorkspaceKit
plugins="$(dirname "$(dirname "$(xcrun --find swiftc)")")/lib/swift/host/plugins/testing"
WORKSPACE_TEXT_RENDER_DIR="$root/images" swift test --disable-automatic-resolution --package-path "$p" -c release \
  -Xswiftc -plugin-path -Xswiftc "$plugins" --filter 'ProjectTests|ReaderTests'
WORKSPACE_PANEL_BENCH=1 WORKSPACE_FILE_BENCH=1 WORKSPACE_TEXT_BENCH=1 \
  swift test --skip-build --package-path "$p" -c release \
  --filter 'ProjectTests.ProjectWindows/(fileSearchBenchmark|textSearchBenchmark|searchLifetimeBenchmark)'
"$p/.build/release/WorkspaceBench" reader
git diff --check HEAD
```
