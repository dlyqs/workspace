# 终端、服务器与账号

2026-12-27 · [阶段主表](../ui-plan.md#阶段主表) · [使用说明](../../README.md) · [维护说明](../overview.md)

本次修改保存在工作区，随 Phase 7 候选包交付。之前的两份试用包仍对应各自的阶段。

## 试用时看什么

1. 在本地终端运行 `seq 1001 1800`，上滚选几行。选区或输入法组字期间暂时停用字号操作。取消选区后，用 ⌘=、⌘- 和 ⌘0 调整与还原当前终端。折叠、展开，再用「回到最新」或「显示 → 回到最新输出」。检查阅读位置、输入焦点和进程。
2. 在新增面板的服务器列表查看别名和状态，或在添加服务器表单输入无效端口 99999。取消即可，无需保存或连接。切到现有 SSH 面板只切换位置。要连接或重连，须明确使用对应操作。
3. 对照下方的合成账号。先找剩余额度和重置时间，再看失败原因与上次成功时间。单行刷新后位置不随额度跳动，需要更新名次时用排序菜单或全部刷新。无需登录或授权读取本机账号。

## 离屏样本

| 场景 | 证据 | 观察 |
| --- | --- | --- |
| 浅色窗口与黑色终端 | [滚动后恢复](./phase6/scroll.png) | 第 1101 行仍在首行，底部按钮覆盖内容，不改变列数。 |
| 未连接的服务器 | [420 pt](./phase6/disconnected.png) · [150 pt](./phase6/compact.png) | 别名过长时从中间省略，保留状态、连接和查看详情。 |
| 长中文、辅助字号与端口错误 | [440 × 420 pt 表单](./phase6/server.png) | 表单内容可滚动，错误和取消、保存留在底部。 |
| 同一组 7 个合成账号 | [改前](./phase6/accounts-before.png) · [改后](./phase6/accounts-900-light.png) | 改前取自 Phase 6 开始时的工作区。额度按相同样本生成，时钟随运行时间变化。超过重置时间显示待更新，避免把旧额度误读为可用额度。不同周期各占一行，最后一组的详情需要向下滚动。 |
| 网络失败与过期数据 | [150 pt 卡片](./phase6/narrow-failure.png) | 刷新操作单独一行，保留错误、过期标记和上次成功时间。 |

## 核验方法与边界

- [终端测试](../../Packages/WorkspaceKit/Tests/TerminalTests/TerminalTests.swift)使用受控 PTY。先写入 1001–1800，滚到 1101 并选择该行，再连续写入 1801–7000。检查前三行和选区不变，取消选区后缩放及还原，验证括号粘贴模式、进程、第一响应者和返回底部。未改提示符、控制序列、链接确认或剪贴板保护。回滚仍受原有行数和字节上限约束。
- 最初离屏缓冲区正确，隐藏窗口却缓存了上一帧。通过实际折叠和恢复使 SwiftTerm 提交新帧，按图层取图。复查发现浅色窗口的默认半透明按钮在黑底终端上几乎不可见。已给按钮增加随窗口外观变化的实底，并断言底色不透明度、命中对象、辅助标签和返回动作。真实滚动手感与对比度仍需用户判断。
- [SSH 连接测试](../../Packages/WorkspaceKit/Tests/SSHTests/ConnectionTests.swift)仅在 127.0.0.1 临时端口运行系统 sshd，使用临时主机、加密客户端密钥、独立配置和 known_hosts，禁用密码登录、转发及用户启动脚本。验证首次核对、拒绝、主机密钥变化、错误口令、取消、主动重试与断开。回环服务器的 shell 以 42 退出后，客户端保留输出和退出码，停在已断开状态。状态取自进程、AskPass 提问和首次输出事件。「SSH 运行中」只说明已有进程输出，不宣称认证成功。未从输出文本猜测登录状态。
- [列表与表单测试](../../Packages/WorkspaceKit/Tests/ProjectTests/OpenListTests.swift)核对新旧配置、隐藏身份、焦点、关闭时取消尚未启动的连接、菜单快捷键和离屏表单。没有单独别名时用短编号区分服务器，保留原有配置。连接前再次比对列表项和当前配置。测试以内存替身隔离密码存储。[工作台测试](../../Packages/WorkspaceKit/Tests/TerminalTests/WorkbenchTests.swift)覆盖分屏、跨窗和放大恢复，另用长中文标题与 40 个目标验证确认框的滚动清单，取消仍排在首位，危险动作不绑定回车。
- [账号测试](../../Packages/WorkspaceKit/Tests/AccountsTests/AccountsTests.swift)将第一行剩余额度从 88% 改为 1%，检查对象、位置、趋势状态和失败后的成功时间，显式排序后再移动。进度提示最初受并行离屏绘制延迟影响，改为从进入忙碌状态起算 120 ms，并限时等待验证。真实键盘焦点与菜单操作另做真机检查。
- [双击 Shift 测试](../../Packages/WorkspaceKit/Tests/ProjectTests/WindowTests.swift)首次跑整组 Release 时，[30 轮区域切换](../../Packages/WorkspaceKit/Tests/ProjectTests/RegionTests.swift)有一次未取得查找输入框。检查发现隐藏窗口仍依赖桌面的鼠标按键，无法回溯证明该次失败的唯一原因。现在离屏窗口默认只接收合成状态，分别检查按住鼠标时不触发、松开后能打开，前台窗口仍检查系统按键。原有区域切换断言保留。

## Release 回归

| 测试组 | 报告项数 | 其中跳过 |
| --- | ---: | ---: |
| TerminalTests | 29 | 0 |
| SSHTests | 14 | 4 |
| AccountsTests | 31 | 0 |
| OpenAITests | 23 | 1 |
| ClaudeTests | 15 | 0 |
| CursorTests | 11 | 0 |
| AntigravityTests | 7 | 1 |
| ProjectTests | 100 | 6 |
| 合计 | 230 | 12 |

最终八组均通过，218 项执行成功。双击 Shift 和 30 轮切换在专项、整组和另外三次独立复跑中均通过。构建提示工具链的两条备用搜索路径不存在，没有链接失败。

- 跳过 SSH 钥匙串绑定 2 项，依赖 asyncssh 的密码服务器 2 项，OpenAI 与 Antigravity 真实登录各 1 项。另有 6 项按环境开关运行的项目基准，留给 Phase 7。未安装额外依赖，未接入外部服务器。
- 统计外另排除 RealCodexCLI、RealClaudeCode、RealGrokCLI 共 5 项，涉及实际客户端或钥匙串。加密密钥口令失败已用临时密钥覆盖，仍未验证密码登录服务器及真实系统授权。
- 两份既有试用包的主程序与源码补丁 SHA-256 和原记录一致。`git diff --check HEAD` 通过。检查未跟踪文件时清理了 [Phase 3 计时表](./phase3/timing.md)末尾的一个空行，数据未变。

## 混合负载抽查

本机 Release，两个离屏窗口，4 路终端、Git 日志、Markdown 和 12 个合成账号。输出 20 秒，每路共 74,427 行，A、B、C、D 的回滚末尾分别核对 10,017、10,017、10,006、10,017 行，序号连续。计时在隔离鼠标输入前完成，本场景不触发双击 Shift。表中时间单位为 ms。

| 项目 | 样本数 | 首次 | P50 | P95 | 最长 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 回显到缓冲区 | 332 | 1.44 | 3.00 | 4.83 | 6.10 |
| 重排 | 480 | 0.74 | 3.82 | 9.27 | 20.89 |
| 重排与离屏绘制 | 480 | 30.59 | 17.24 | 28.74 | 81.18 |
| 主线程采样间隔 | 6,972 | 1.42 | 3.05 | 3.24 | 32.81 |

输出时 CPU 约 17%，进程峰值 214.8 MiB，包含绘制缓存。预热后开关 100 次，静置 6 秒，物理内存从 131.5 到 131.7 MiB，描述符保持 30，结束时子进程为 0。此次抽查的重排加绘制 P95 接近 30 ms 目标，最长一次 81.18 ms。Phase 7 需按相同输入交换顺序测两轮，检查长尾和剔除位图的内存。尚未验证真实显示帧率。

## 命令行复测

从仓库根目录运行，使用已缓存的依赖。测试内的 Git 写操作仅针对隔离样本，SSH 仅使用临时回环服务器。

```bash
root=$(mktemp -d)
mkdir -p "$root/home" "$root/images"
export HOME="$root/home" CFFIXED_USER_HOME="$root/home" GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
export WORKSPACE_SIGNING_DIR="$root/home/sign" WORKSPACE_SIGN_IDENTITY=-
export WORKSPACE_RENDER_DIR="$root/images"
unset WORKSPACE_TEST_KEYCHAIN WORKSPACE_TEST_LOCAL WORKSPACE_SSH_PYTHON SSH_AUTH_SOCK
source Scripts/swiftpm-env.sh
p=Packages/WorkspaceKit
plugins="$(dirname "$(dirname "$(xcrun --find swiftc)")")/lib/swift/host/plugins/testing"
checkWorkspace() {
  swift test --disable-automatic-resolution --package-path "$p" -c release \
    -Xswiftc -plugin-path -Xswiftc "$plugins" "$@"
}
checkWorkspace --filter 'findFileFromRunningTerminal|comparisonSizesAndKeyboardRoutes|authenticationFailureAndCancellationAreLocalToOneAttempt'
for group in TerminalTests SSHTests AccountsTests OpenAITests ClaudeTests CursorTests AntigravityTests ProjectTests; do
  checkWorkspace --skip-build --filter "^$group\\." --skip 'Real(CodexCLI|ClaudeCode|GrokCLI)' || exit 1
done
"$p/.build/release/WorkspaceBench" mixed 20
git diff --check HEAD
```
