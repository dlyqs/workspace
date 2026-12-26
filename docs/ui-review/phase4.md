# Phase 4 · 提交范围、同步与冲突恢复

2026-12-26 · [计划](../ui-plan.md#phase-4) · [架构](../overview.md#关键数据流)

本批变更在 main 工作区，随 Phase 7 候选包交付。已有的 [Phase 3 试用包](./phase3.md) 保留原内容，不能用它验证下列新操作。

## 部分暂存怎样核对

在测试仓库里，先暂存重试次数从 1 到 3 的改动和对应测试，再把超时从 30 改到 60，另留一份未跟踪的笔记。勾选独立于阅读位置，暂存与取消暂存仍是单独的菜单动作。

1. 选「本地提交…」。宽窗同时列出提交和保留的文件。点本次提交的 Route.swift，差异里只有重试次数变化。
2. 切到「留在工作区」的同一路径，看到超时从 30 到 60。取消后可继续在原位置审阅。勾入工作区版本会一起勾入暂存部分，核对页对这个文件只计一次。
3. 只提交已暂存版本。实际提交和索引中的超时仍为 30，工作区是 60，笔记未跟踪。「提交并推送…」还要核对来源、实际目标、上游设置及已有待推送提交。

| 900 × 540 pt · 本次提交 | 420 × 540 pt · 留在工作区 |
| --- | --- |
| ![已暂存版本](./phase4/wide.png) | ![工作区保留版本](./phase4/narrow.png) |

[推送确认图](./phase4/push.png) · [合并冲突图](./phase4/conflict.png) · [分支入口图](./phase4/branches.png)

第一版窄窗列表会把正在查看的保留项藏在滚动区域下方。复查后将两组改为可直接切换的分段控件，选中行与下方版本同步。图片来自隐藏窗口离屏绘制，不能证明真实鼠标、键盘和旁白体验。

## 验证覆盖

| 路径 | 关键断言 |
| --- | --- |
| [候选索引与实际树](../../Packages/WorkspaceKit/Tests/GitTests/CommitPreviewTests.swift) | 取消前后遍历测试仓库含 .git 的普通文件，逐一比较相对路径和字节。覆盖首次提交、改名后再编辑、含特殊字符的文件、未选的暂存内容、改变推送地址。 |
| [项目内操作](../../Packages/WorkspaceKit/Tests/ProjectTests/GitOperationTests.swift) | 两个面板改选或修改消息、外部改写同一文件或索引、目标分支移动和同提交换分支都使旧确认失效。核对部分暂存的加入、取消、实际提交树与保留内容。获取只更新跟踪引用，拉取快进再更新工作区。 |
| [提交与推送](../../Packages/WorkspaceKit/Tests/ProjectTests/ProjectTests.swift) | 本地 bare 接收钩子拒绝后保留本地提交号，远端仍是原提交。重试只推送，成功后双方指向同一个提交，总数仍为 2。提交钩子失败保留草稿，取消运行中的提交不留索引锁。 |
| [冲突恢复](../../Packages/WorkspaceKit/Tests/GitTests/WriteTests.swift) | 合并核对双方和父提交、手工结果、删除、重新生成和中止。变基核对实际左右来源、连续冲突、继续、跳过和中止。项目层另测旧确认不能覆盖手工改写，标记后检查索引和变基后的父提交。 |

## 命令行复测

在仓库根目录使用缓存依赖。只向隔离工作仓库与本地 bare 仓库写入。设置 file 协议时，原有连接失败用例通过本地 bare 传输程序模拟拒绝，不连接 SSH。

```bash
root=$(mktemp -d)
mkdir -p "$root/home" "$root/images"
export HOME="$root/home" CFFIXED_USER_HOME="$root/home" GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file WORKSPACE_SIGNING_DIR="$root/home/sign" WORKSPACE_SIGN_IDENTITY=-
unset WORKSPACE_TEST_KEYCHAIN
export WORKSPACE_OPERATION_IMAGES="$root/images" WORKSPACE_RENDER_DIR="$root/images"
Scripts/test.sh GitTests ProjectTests CoreTests TerminalTests
git diff --check HEAD
```

四组通过。Swift Testing 报告 GitTests 30、ProjectTests 94、CoreTests 24、TerminalTests 27 项，合计 175 项，含 7 项默认跳过。项目切换、整窗、差异、文件、正文、查找生命周期 6 项专项基准按后续排期运行。真实钥匙串用例未启用。命令行工具仍提示备用链接路径不存在，构建与测试成功。

新增验证还覆盖两种提交期变化。提交钩子改变了实际树时，应用显示已生成的本地提交号并停止推送。另一个程序在提交期间向真实索引写入新版本时，应用保留它并提示重新核对。上述检查在本机模拟，仓库钩子及过滤器仍在信任边界内。Git 写入队列只串行化工作台自身操作，无法锁住外部进程。

未启动图形应用，未操作用户数据、真实账号或外部远端。首包与审阅包的主程序和源码补丁 SHA-256 均与原记录一致。本阶段没有安装、发布或在交付仓库提交。实际点击、分屏手感、输入法、旁白和用户对照验收留到 Phase 8。
