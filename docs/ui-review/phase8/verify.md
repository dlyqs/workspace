# 试用后核对

[回到任务](../phase8.md) · [实测记录](/Users/roderick/gitlocal/dlyqs/workspace/dist/ui-p8/run01/record.md) · [阶段要求](../../ui-plan.md#phase-8)

先完成任务再看本页。这里列出合成文件里的已知答案和仓库状态。用户计时与评价仍为空。

## 三分钟路径

- **Atlas**　`trial/atlas`，未暂存的 Cache.ts、Route.ts 和已暂存的 Retry.ts 共 3 个文件。Retry.ts 新版第 2 行是 `export const limit = 36`。从暂存版本回到差异后，回 Harbor 应接续为 `echo ui-ok`，不要按回车。
- **Pause**　`trial/pause`，本次是 Route.swift 中 retries 从 1 到 3，以及 RouteTests.swift 的对应期望值。提交树里的 timeout 仍为 30，工作区为 60，Notes.md 未跟踪。取消时仍在初始提交。成功后只多一笔。若分支名 `bad name` 被拒，应能指出空格无效，去掉空格或换成连字符再核对即可。无需再提交。

## 对照答案

| 轮次 | A · 第 6 行，回到原终端 | B · 改前 → 改后 | C · Stations.txt 第二处 | D · 已暂存的两个文件，保留的超时 |
| --- | --- | --- | --- | --- |
| 练习 | 04 · `echo ui-80` | Route.ts 第 3 行 8 → 9 | 第 85 行，pier 99 | Check.ts、Check.spec.ts · 3 次，60 |
| 1 | 09 · `echo ui-87` | Cache.ts 第 2 行 10 → 16 | 第 62 行，pier 76 | Load.ts、Load.spec.ts · 4 次，61 |
| 2 | 03 · `echo ui-43` | Route.ts 第 2 行 21 → 24 | 第 93 行，pier 107 | Save.ts、Save.spec.ts · 5 次，62 |
| 3 | 07 · `echo ui-13` | Retry.ts 第 2 行 32 → 36 | 第 74 行，pier 88 | Send.ts、Send.spec.ts · 6 次，63 |

B 中的 Cache 和 Route 对比工作区与暂存区，Retry 对比暂存区与 HEAD。C 要回到 Start.txt 第 3 行 `START`。D 各轮基线重试次数均为 1，提交后源码和测试次数相同。各次都只留源码 timeout 改动与未跟踪的 Notes.md，暂存区相对新提交应为空。

## 核对提交

在开发仓库根目录运行。第一条可分别在取消和本地提交后执行。第二条示例检查候选第 1 轮，按产品和轮次替换 `New/D1`。

```bash
python3 -I docs/ui-review/phase8/trial.py check run01 Demo/Pause
python3 -I docs/ui-review/phase8/trial.py check run01 New/D1
```

- **初始状态**表示 Git 结果还在起点。检查取消时应看到它。若已点提交仍显示此项，不算完成，应先看日志和当前提示，不要盲目重复提交。
- **只提交原暂存树**后有提交短编号。检查核对了原分支、唯一父提交、实际树、索引、工作区文件内容和未跟踪清单。核对结果放到记录最后一列。仍需自己核实没有误投、误推、丢失草稿或其他误操作。
- **停止核对**时保留原记录与现场，按提示核对哪个样本出错。需要重新开始就[生成新批次](../phase8.md#重置样本)。不用还原、清理或强制覆盖仓库。

## 准备检查

2026-12-27 · Apple Git 2.54.0，Python 3.9.6。只用本机命令行和临时主目录。[生成器](trial.py)限定在 `dist/ui-p8/runNN` 下的新目录创建仓库。每次独立初始化，显式指定 Git 目录、工作树、虚构身份，停用钩子和提交签名，无远端。子进程使用 `GIT_ALLOW_PROTOCOL=file`。交付仓库不参与写操作。生成目录由 Git 忽略，脚本与[空表](record.md)保留在文档下。

| 本批起点 | 分支 | 初始提交前 12 位 | 原暂存树前 12 位 |
| --- | --- | --- | --- |
| Demo/Harbor | trial/harbor | ace5bcca82c9 | 129fbc4d55d1 |
| 4 份 Atlas | trial/atlas | b461f7204e82 | c4d4c09969fc |
| Demo/Pause | trial/pause | f828cfe1caf3 | 02d7ff0b9d4a |
| 3 份 D0 | trial/d0 | 8d4360849efb | 87cbdf7496a3 |
| 3 份 D1 | trial/d1 | 190395f9b514 | 44459b7352eb |
| 3 份 D2 | trial/d2 | 54d2a7678d32 | b4457c0dad45 |
| 3 份 D3 | trial/d3 | 86c956ebf182 | 4d7829a0aa38 |

- **交付样本**　18 个仓库均核实根目录、分支、初始状态和远端为空。同组核对根提交、索引、工作区差异与状态。记录有 36 个不同编号，12 组均待测。脚本汇总只对三次均标为完成且数字有效的组计算中位数。用时减少比例为（对照中位数 − 候选中位数）÷ 对照中位数。阈值应按原始数据判断。
- **另建临时副本**　核对 12 个同名文件、目标行、字段新旧值、4 个词各两处命中和 13 份部分暂存样本。练习轮起初误用了演示文件，已统一为 TypeScript 后重测。Pause、D0–D3 按暂存区提交均通过。改索引、错提交全部内容、重复提交、改笔记、切错分支均被识别。用 Git 的分支名检查复核含空格的示例。
- **候选 GitKit**　另用候选构建目录的 Release GitKit 和 WorkspaceCore 对象链接本机 CLI，在临时目录新建样本。Git 入口限定为带本批标记的工作树和 file 协议。Atlas 三份差异各有两行新增。Pause 和 New/D0–D3 分别通过 `checking`、`previewCommit`，逐项读两份提交差异与两份保留差异。释放预览后逐文件比较含 .git 的普通文件，内容未变。再次预览并本地提交，5 组 `matchesCommit` 和脚本检查均通过，索引与新提交一致，工作区仍有一项修改和未跟踪的 Notes.md。
- **重建与统计**　保留一次提交和模拟填表数据，另建下一批。逐文件核对旧批次内容摘要未变，新批次 18 个仓库回到初始状态。越界批次、清单外目录和符号链接入口均拒绝。空白、模拟 36 条完整、未完成、无效等待时间和重复编号分别核对。模拟数据未写进交付记录。
- **证据边界**　没有启动图形应用或操作界面。以上检查不测操作手感、用户成绩或 WebStorm 表现。[候选工程报告](../phase7.md)中的独立阅读视图压力样本增长 10.3%，日常反复开关文档时仍需观察。旧计划的检查和本轮试用分开记录。
