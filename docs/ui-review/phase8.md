# Workspace 真机试用

[打开候选版](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p7/Workspace.app) · [填写本轮记录](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/record.md) · [三方对照](#三方对照) · [核对答案](phase8/verify.md) · [重置样本](#重置样本)

**先保存手头工作，退出其他 Workspace 版本。** 候选和原版都是 0.1.0 (1)，可能共用布局、最近项目和偏好。应用启动会检查本机登录状态，临时签名可能触发授权提示。试用无需登录、授权钥匙串、连服务器或推送。要与日用环境分开，可在已有的独立测试环境中试用。不要清空或替换现有布局。

**只打开下文链接的单个项目。** 在“文件 → 打开文件夹”中选它，或按 ⇧⌘G 粘贴它的绝对路径。首次看 Git 时，确认是合成项目，才点“信任此项目”。每个项目都有独立的 `.git` 和虚构作者，没有远端。父目录仍在开发仓库内，**不要把 run01、Demo 或产品目录当成项目打开**。只在 Pause 和 D0–D3 做本地提交。

## 先用三分钟

**第一眼，约 30 秒。** 先别查操作方法。打开候选，看原样恢复的窗口。前 5 秒里能指出当前项目、输入会落在哪里、谁有改动、Git 在哪里吗？没看到就记下。若只恢复了终端，先看能否直接输入。空启动留给无历史布局的独立测试环境。

**来回切，约 90 秒。** 同窗分两个标签打开 [Harbor](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/Demo/Harbor) 和 [Atlas](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/Demo/Atlas)。先到 Atlas 确认 Git 已就绪，选中未暂存的 Cache.ts，回文件区。到 Harbor 的项目终端，输入 `echo ui-`，先不按回车。

- 从 Harbor 找到 Atlas 的 3 处变更。依次看 Cache、Route、Retry，点 Retry 新行的行号读源码，退回原差异，再回 Harbor 续写 `ok`。检查文字是否正好是 `echo ui-ok`，无需执行。记下第一处犹豫、错选或失焦。
- 需要提示时再看这行。用“新建标签页”后再打开文件夹，可避免自动分屏。宽窗点 Atlas 旁的数字，按两次 ↓，点行号，⌘[ 返回，⌥⌘P 切回。窄窗先展开侧栏。点项目名回上次位置。照着提示完成的步骤请标注。

**提交前暂停，约 60 秒。** 打开 [Pause](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/Demo/Pause)，到 Git，点“准备提交”，写入 `retry`，选“本地提交…”。看清分支、提交文件数，同一个 Route.swift 哪些行会进提交、哪些会留下。先取消一次，看草稿、勾选、阅读位置是否还在。只试方向可以停在这里。

**补齐实测。** 在同一窗口把标签补至 12 个，可用项目文件查找后按 ⌘↩ 另开文件标签。重复 Harbor 往返，试缩窄和放宽、放大还原、触控板拖动后按 Esc、中文组字及选字。再回 Pause，核对后只提交已暂存的两个版本，按[结果表](phase8/verify.md)验证。试失败提示时，在 Pause 选“新建分支”，输入含空格的 `bad name`，不勾切换，点“新建”。记下原因与下一步，不必创建有效分支。

## 三方对照

使用同一台 Mac、相同窗口尺寸、缩放、供电和起始焦点。记下屏幕、刷新率、系统、键位、插件、Git 暂存方式和索引状态。冷启动另记，等索引与状态就绪再计热态。各用熟悉的最快路径，可绕行并如实计时。功能缺失、起点无法复现或结果不对时按未完成记录。

| 产品 | A、B、C 用同一份 Atlas | 练习 D0 | 第 1 轮 | 第 2 轮 | 第 3 轮 |
| --- | --- | --- | --- | --- | --- |
| [原版 Old](/Users/roderick/gitlocal/dlyqs/workspace/dist/Workspace.app) · `52b79e351147` | [Atlas](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/Old/Atlas) | [D0](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/Old/D0) | [D1](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/Old/D1) | [D2](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/Old/D2) | [D3](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/Old/D3) |
| [候选 New](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p7/Workspace.app) · `59367ca626f7` | [Atlas](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/New/Atlas) | [D0](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/New/D0) | [D1](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/New/D1) | [D2](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/New/D2) | [D3](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/New/D3) |
| 常用 WebStorm Web · 记录实测版本 | [Atlas](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/Web/Atlas) | [D0](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/Web/D0) | [D1](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/Web/D1) | [D2](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/Web/D2) | [D3](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/Web/D3) |

原版按 [Phase 7 退回入口](phase7.md#三分钟试用)选取。离屏基线从 `207b729` 构建，不能直接当作这个旧包的真机成绩。如果平时用另一版 Workspace，写明版本和路径末段，整组固定同一对照。切换版本时完全退出上一个。退回时退出候选，再开原版。旧版本再次保存可能丢失新版布局字段，切换版本不会恢复进程或撤销 Git 操作。

### 计时任务

每个产品先练习一次 A–D，再按下表顺序各做三轮。每轮一个产品做完 A–D 再换下一个。计时从看到当次目标起，到正确回到指定位置或核对完成为止。每次都实际定位，避免凭记忆作答。

| 轮次和产品顺序 | A　目录号 | B　文件和字段 | C　项目搜索词 | D　目标 |
| --- | --- | --- | --- | --- |
| 练习，不计分 | 04 | Route.ts 的 delay | reef-04 | D0 · Check |
| 1　Old → New → Web | 09 | Cache.ts 的 limit | pine-29 | D1 · Load |
| 2　New → Web → Old | 03 | Route.ts 的 limit | tide-53 | D2 · Save |
| 3　Web → Old → New | 07 | Retry.ts 的 limit | dune-76 | D3 · Send |

- **A 切换与返回**　在 Atlas 按 01–12 顺序打开 `Ports/01/index.ts` 至 `Ports/12/index.ts`，保留 12 份文件。项目终端先输入 `echo ui-`。到指定目录的同名文件读第 6 行 gate 的数值，回到原终端接上该值，停在回车前。每轮还原半行。
- **B Git 审阅**　在 Atlas 的 `Start.txt` 第 3 行起步，不显示差异。浏览 3 个变更，指出目标字段改前和改后值，打开对应版本的新行源码，回到相同文件、版本与差异行。记下首次读到差异的耗时和跨文件次数。
- **C 搜索和定位**　从同一 `Start.txt` 第 3 行出发，搜整个 Atlas 的指定字面量。读第二处命中所在行的 pier 值，回到原行。每轮先清空旧查询。
- **D 选择性提交**　打开对应的独立 D 仓库，从文件区的源码第 1 行起步，提交消息为空。将**已暂存**的重试次数与对应测试一起提交一次，消息用 `retry`，保留超时修改和笔记。核对分支、实际提交和剩余内容后停表。[只读检查](phase8/verify.md#核对提交)放在计时结束后，树不符就记错误。

### 留下结果

每次点击、组合键、单次拖放和连续输入一段文字各算一次动作。等待算在总时间内，另记误选、重做、等待和错误。卡住也保留已花的时间与动作，不挑最快的一次。跨项目终端往返单独评价。

按[本轮表格](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/record.md)逐项填，或直接回复已测编号和结果。文字即可，图片或视频自愿且请脱敏。另记真实输入法、全屏与跨屏、触控板、连续滚动、减少动态效果、降低透明度、对比度、大字、键盘焦点和旁白朗读，至少完成一次日常工作。没有条件验证的项目写明缺口。

[计划通过线](../ui-plan.md#同任务对照)按三次中位数判断。A、B 对原版各节省至少 20% 时间，或少至少 2 次动作且不变慢。对 WebStorm 至少 3 项快 15% 以上，须含 A、B，其余项最多慢 10%。结果都要正确，零误投、丢工作和错误写入。请分别给高级感、简洁度、切换连续性打 1–5 分，目标各至少 4 分。最后说明整体是否优于对照、是否愿意日用和是否验收。未达预期时保留原话及具体位置。

## 重置样本

本机 `run01` 已生成，首次试用不用跑命令。重试时只需从开发仓库根目录运行第一条。它会输出一个**新编号**，保留之前的仓库、提交和记录。换用新目录下的相同相对路径，上方链接始终指向首次样本。

```bash
python3 -I docs/ui-review/phase8/trial.py new
```

以下两条只读命令分别核对样本、统计录入的时间和动作。按实际编号替换 `run01`。

```bash
python3 -I docs/ui-review/phase8/trial.py check run01
python3 -I docs/ui-review/phase8/trial.py summary run01
```

[样本与统计脚本](phase8/trial.py) · [空白模板](phase8/record.md) · [检查范围和已知限制](phase8/verify.md#准备检查) · [工程报告](phase7.md)
