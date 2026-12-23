# 多窗口界面改造 · 交接记录

阶段状态只看[计划主表](./window-redesign-plan.md#阶段主表)，本文只记录谁在写、从哪里继续。

## 归属

| 项目 | 当前值 |
| --- | --- |
| 已完成批次 | B1（Phase 1）、B2（Phase 2、3，`local_f8a4441a-3f99-4a63-b89f-d9cc510ddd3d`）、B3（Phase 4、5，`local_dc59b01f-997e-4ee2-9074-89efd941bada`） |
| 交接状态 | `finished`，已到达全局终点，接力关闭，不再创建会话 |
| 最后一次令牌 | `B3-7e1f90c2ad46`，已用完 |

## 代码基线

- 目录 `/Users/roderick/gitlocal/dlyqs/workspace`，分支 `main`，HEAD `6a2674fe2b72515436be90b236531652a788ab4e`。全部改动未提交。
- 代码摘要 `a00ad7f9f13e433359a6f408223b0accf232cf133f864705fe1761131df516dd`，在仓库根目录计算：

```bash
{ git diff HEAD --binary -- Packages Scripts; git ls-files -o --exclude-standard -z -- Packages docs/prototypes | sort -z | xargs -0 shasum -a 256; } | shasum -a 256
```

- 最终代码上 `Scripts/test.sh` 全部 10 组通过。未设置环境变量的钥匙串与真实 SSH 密码测试照旧跳过，改动前也是如此。
- 试用版 `dist/preview/Workspace.app` 由同一份代码生成，没有启动过。`dist/Workspace.app` 未改动。

## 授权与限制

- 原话“请高效执行模式完成该计划”，范围与设置见[计划](./window-redesign-plan.md#阶段主表)。
- 未授权提交、推送、发布或删除数据，也未授权并行会话。
- Phase 1 的人工关口已通过，用户原话“确认界面稿”。
- 不退出、重启用户正在运行的应用。助手不启动图形界面，不用 Playwright、界面自动化或 Computer Use。
- 慢命令拆成互不依赖的部分并行运行，不减少检查。检查脚本控制在一分钟左右。不做全盘搜索。

## 会话工具

新会话用 `mcp__ccd_session__start_session`（`user_asked`、`fresh`、`use_worktree: false`）创建，先只读核对并回复 READY。随后用 `SendMessage` 按 `local_…` 标识发一次开始消息。

## 继续

没有剩余阶段。下一步由用户按[验收清单](./acceptance.md)做真机检查，先做“新界面”一节。发现问题时重开对应阶段。

以下内容对后续维护仍有用：

- **编译参数**　单独构建时使用与 `Scripts/test.sh` 相同的 `-plugin-path` 参数，否则每次切换都会整包重编。
- **离屏检查**　设置 `WORKSPACE_RENDER_DIR` 后运行 `TerminalTests`、`ProjectTests` 可导出图片，不启动图形界面。
- **工具栏**　标签栏这类弹性项只能给宽度范围，给出偏好宽度会让整项被收进溢出菜单。工具栏的可见性会同步给所有同名工具栏。
- **性能对比**　用 `git archive` 导出旧提交到暂存目录构建，新旧两版交替运行，不要同时运行。
