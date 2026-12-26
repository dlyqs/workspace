import Foundation
import GitKit
import Observation

/// 执行前供用户核对的内容。全部 Git 确认框共用同一种形式。
@MainActor @Observable
public final class OperationPrompt: Identifiable {
    let title: String
    let confirm: String
    var facts: [(label: String, value: String)] = []
    var warnings: [String] = []
    var commits: [GitCommit] = []
    var total = 0
    var review: CommitReview?
    var isDestructive = false
    var fieldLabel: String?
    var text = ""
    var option: String?
    var isOptionOn = true
    /// 第二个可选做法，例如分叉时的变基。
    var alternative: (title: String, perform: @MainActor () -> Void)?
    @ObservationIgnored let perform: @MainActor (OperationPrompt) -> Void

    init(_ title: String, confirm: String, perform: @escaping @MainActor (OperationPrompt) -> Void) {
        self.title = title
        self.confirm = confirm
        self.perform = perform
    }
}

/// 用户从某个窗口发起的 Git 操作。需要确认时在该窗口显示。
@MainActor
public final class GitActions {
    public let session: ProjectSession
    private let present: (OperationPrompt) -> Void

    public init(session: ProjectSession, present: @escaping (OperationPrompt) -> Void) {
        self.session = session
        self.present = present
    }

    private var snapshot: GitSnapshot { session.snapshot }
    private var branchName: String { snapshot.branch ?? "当前提交" }

    // MARK: 信任

    func requestTrust() {
        let prompt = OperationPrompt("信任“\(session.name)”？", confirm: "信任") { [session] _ in session.trust() }
        prompt.facts = [("位置", session.path)]
        prompt.warnings = ["查看变更、提交和同步会运行此仓库配置的钩子、过滤程序和凭据助手。请只信任来源可靠的项目。"]
        present(prompt)
    }

    /// 核对时冻结窗口看到的版本。写入必须沿用这一份仓库副本，不能在确认后重新选择目标。
    private func prepare(_ title: String = "正在核对仓库",
                         _ body: @escaping @MainActor (GitRepository) async throws -> OperationPrompt?) {
        guard let status = session.status, !status.isTruncated, session.problem == nil else {
            session.notice = ProjectNotice(.attention, "仓库状态不完整，请刷新后再操作")
            return
        }
        let expected = snapshot
        session.perform(title, refreshes: false) { [self] repository in
            let checked = try await repository.checking(expected, status: status)
            if let prompt = try await body(checked) {
                try Task.checkCancellation()
                guard session.snapshot == expected, session.status == status else { throw GitWriteError.changed }
                session.followUp = { [self] in present(prompt) }
            }
            return session.notice
        }
    }

    // MARK: 暂存与提交

    func stage(_ changes: [GitFileChange]) { changeIndex(changes, stage: true) }
    func unstage(_ changes: [GitFileChange]) { changeIndex(changes, stage: false) }

    private func changeIndex(_ changes: [GitFileChange], stage: Bool) {
        guard let status = session.status, Set(changes).isSubset(of: status.changes) else {
            session.notice = GitText.describe(GitWriteError.changed)
            return
        }
        let partial = changes.filter { session.commit.partiallyStaged.contains($0.path) }
        let title = stage ? "正在暂存" : "正在取消暂存"
        let update: @MainActor (GitRepository) async throws -> ProjectNotice? = { repository in
            if stage { try await repository.stage(changes) } else { try await repository.unstage(changes) }
            return nil
        }
        if partial.isEmpty {
            let expected = snapshot
            session.perform(title) { try await update($0.checking(expected, status: status)) }
            return
        }
        prepare { [session] checked in
            let prompt = OperationPrompt(stage ? "用工作区内容覆盖已暂存的部分？" : "取消暂存？",
                                         confirm: stage ? "暂存全部" : "取消暂存") { _ in
                session.perform(title, checking: checked, update)
            }
            prompt.warnings = ["\(partial.map(\.path).joined(separator: "、")) 只暂存了一部分。工作区文件不会改变，但已挑选的部分暂存无法恢复。"]
            prompt.isDestructive = true
            return prompt
        }
    }

    var canCommit: Bool {
        session.canStartOperation && session.status?.isTruncated == false && session.problem == nil && session.conflicts == 0
            && !session.commit.selection.isEmpty && !session.commit.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func commit() { reviewCommit(push: false) }
    func commitAndPush() { reviewCommit(push: true) }

    private func reviewCommit(push: Bool) {
        guard canCommit, let status = session.status else { return }
        let selection = session.commit.selected(in: status), revision = session.commit.revision
        prepare("正在核对提交内容") { [self] checked in
            let plan = push ? try await checked.pushPlan() : nil
            let preview = try await checked.previewCommit(selection)
            guard revision == session.commit.revision else { throw GitWriteError.changed }
            let review = CommitReview(session: session, preview: preview, status: status, selection: selection, push: plan)
            let prompt = OperationPrompt("核对本次提交", confirm: push ? "提交并推送" : "本地提交") { [self] _ in
                guard !review.changed, review.failure == nil else {
                    session.notice = GitText.describe(GitWriteError.changed)
                    return
                }
                session.perform("正在提交", checking: checked) { [self] in
                    guard !review.changed else { throw GitWriteError.changed }
                    return try await submit(review, in: $0)
                }
            }
            prompt.review = review
            return prompt
        }
    }

    private func submit(_ review: CommitReview, in checked: GitRepository) async throws -> ProjectNotice {
        let result = try await checked.commit(review.selection, message: review.message, expectedHead: review.head, preview: review.preview)
        if session.commit.message == review.message { session.commit.message = "" }
        let id = result.commit.prefix(8)
        if result.indexIsStale {
            return ProjectNotice(.attention, "已提交 \(id)，暂存区已变化或正被占用。请核对暂存区，尚未推送")
        }
        guard (try? await review.preview.matchesCommit(result.commit)) == true else {
            return ProjectNotice(.attention, "已在本地提交 \(id)，实际内容与预览不一致或无法核对。请在日志中检查提交和钩子，尚未推送")
        }
        guard let plan = review.push else { return ProjectNotice(.success, "已在本地提交 \(id)") }
        session.updateActivity("正在推送 \(id)")
        do {
            guard let repository = session.repository, repository.gitDirectory == checked.gitDirectory else { throw GitWriteError.changed }
            let latest = try await repository.pushPlan()
            guard latest.sameDestination(as: plan), latest.tip == result.commit else { throw GitWriteError.changed }
            try await repository.push(latest)
            return ProjectNotice(.success, "已提交 \(id) 并推送到 \(plan.destination)")
        } catch {
            var notice = GitText.describe(error)
            notice.title = "提交已完成，推送失败 · \(id) 已保留在本地。\(notice.title)"
            notice.recovery = ("重试推送", { [weak self] in self?.push(retrying: (result.commit, plan)) })
            return notice
        }
    }

    // MARK: 同步

    public func fetch() {
        let remotes = snapshot.remotes.joined(separator: "、")
        prepare { [session] checked in
            let prompt = OperationPrompt("获取远程更新？", confirm: "获取") { _ in
                session.perform("正在获取", checking: checked) {
                    try await $0.fetch()
                    session.didFetch()
                    return ProjectNotice(.success, "已获取远程更新，当前分支未移动")
                }
            }
            prompt.facts = [("来源", remotes), ("目标", "\(session.name) 的本地远程跟踪引用")]
            prompt.warnings = ["更新跟踪引用，不合并到当前分支，也不改工作区文件。"]
            return prompt
        }
    }

    public func pull() {
        guard let upstream = snapshot.currentRef?.upstream else { session.notice = GitText.describe(GitWriteError.noUpstream); return }
        let branch = branchName
        prepare { [self] checked in
            let prompt = OperationPrompt("拉取到 \(branch)？", confirm: "拉取") { [self] _ in
                session.perform("正在拉取", checking: checked) { [self] repository in
                    let result = try await repository.pull()
                    if upstream.hasPrefix("refs/remotes/") { session.didFetch() }
                    switch result {
                    case .upToDate: return ProjectNotice(.success, "\(branch) 已包含上游的全部提交")
                    case .fastForwarded: return ProjectNotice(.success, "\(branch) 已快进到上游版本")
                    case let .diverged(upstream, ahead, behind):
                        await session.reload(.all)
                        guard let ref = snapshot.refs.first(where: { $0.name == upstream }) else { throw GitWriteError.noUpstream }
                        let choice = OperationPrompt("\(branch) 与 \(ref.shortName) 已分叉", confirm: "合并") { [self] _ in integrate(.merge, ref) }
                        choice.facts = [("项目", session.name), ("本地独有", "\(ahead) 个提交"), ("上游独有", "\(behind) 个提交")]
                        choice.warnings = ["无法直接快进。合并保留两侧历史，变基将本地提交重写到上游之后。下一步核对提交。"]
                        choice.alternative = ("变基", { [self] in integrate(.rebase, ref) })
                        session.followUp = { [self] in present(choice) }
                        return nil
                    }
                }
            }
            prompt.facts = [("来源", GitText.upstreamName(upstream)), ("目标", "\(session.name) · \(branch)")]
            prompt.warnings = ["读取最新上游，只在可以快进时更新分支和工作区。分叉时停下，由你选择合并或变基。"]
            return prompt
        }
    }

    public func push() { push(retrying: nil) }

    private func push(retrying expected: (String, GitPushPlan)?) {
        prepare("正在核对推送目标") { [self] checked in
            let plan = try await checked.pushPlan()
            if let (id, original) = expected, plan.tip != id || !plan.sameDestination(as: original) { throw GitWriteError.changed }
            guard plan.count > 0 || plan.createsRemoteBranch else {
                session.notice = ProjectNotice(.attention, "按本地跟踪记录没有待推送提交。如需核实远程，请先获取")
                return nil
            }
            let prompt = OperationPrompt("推送到 \(plan.destination)？", confirm: "推送") { [self] _ in
                session.perform("正在推送", checking: checked) { [self] repository in
                    do { try await repository.push(plan) } catch {
                        var notice = GitText.describe(error)
                        notice.title = "\(plan.tip.prefix(8)) 尚未确认推送。\(notice.title)"
                        notice.recovery = ("重试推送", { [weak self] in self?.push(retrying: (plan.tip, plan)) })
                        return notice
                    }
                    return ProjectNotice(.success, "已推送到 \(plan.destination)")
                }
            }
            prompt.facts = [("项目", session.name), ("来源", "\(plan.branch) · \(plan.tip.prefix(8))"),
                            ("目标", plan.destination + (plan.createsRemoteBranch ? "（新建）" : "")), ("待推送", "\(plan.count) 个提交")]
            prompt.commits = plan.commits
            prompt.total = plan.count
            if plan.setsUpstream { prompt.warnings.append("推送后会将 \(plan.destination) 设为上游。") }
            return prompt
        }
    }

    // MARK: 分支

    func switchTo(_ ref: GitRef) {
        // 已有同名本地分支时切换到它，否则新建并跟踪远程分支。
        var target = ref
        if ref.kind == .remote, let slash = ref.shortName.firstIndex(of: "/") {
            let name = ref.shortName[ref.shortName.index(after: slash)...]
            if let local = snapshot.refs.first(where: { $0.name == "refs/heads/\(name)" }) {
                guard local.upstream == ref.name else {
                    session.notice = ProjectNotice(.attention, "已有名为 \(name) 的本地分支，且未跟踪 \(ref.shortName)。请从该远程分支新建其他名称的分支")
                    return
                }
                target = local
            }
        }
        prepare { [self, target] checked in
            guard snapshot.refs.contains(ref), snapshot.refs.contains(target) else { throw GitWriteError.changed }
            let prompt = OperationPrompt("切换到 \(target.shortName)？", confirm: "切换") { [session] _ in
                session.perform("正在切换到 \(target.shortName)", checking: checked) {
                    try await $0.switchTo(target)
                    return ProjectNotice(.success, "已切换到 \(target.shortName)")
                }
            }
            prompt.facts = [("当前", branchName), ("目标", "\(target.shortName) · \(target.commit.prefix(8))")]
            prompt.warnings = [target.kind == .remote ? "新建本地跟踪分支并更新工作区。" : "更新工作区。若会覆盖未提交的修改，Git 将拒绝切换。"]
            return prompt
        }
    }

    public func createBranch(from ref: GitRef?) {
        let start = ref?.shortName ?? snapshot.branch ?? snapshot.head.map { String($0.prefix(8)) }
        prepare { [self] checked in
            if let ref, !snapshot.refs.contains(ref) { throw GitWriteError.changed }
            let prompt = OperationPrompt("新建分支", confirm: "新建") { [session] prompt in
                let name = prompt.text.trimmingCharacters(in: .whitespaces), switching = prompt.isOptionOn
                session.perform("正在新建分支", checking: checked) {
                    try await $0.createBranch(name, at: ref?.name, switching: switching)
                    return ProjectNotice(.success, switching ? "已新建并切换到 \(name)" : "已新建 \(name)")
                }
            }
            prompt.facts = [("项目", session.name), ("起点", start ?? "尚无提交")]
            prompt.fieldLabel = "分支名称"
            prompt.option = "新建后切换到该分支"
            return prompt
        }
    }

    // MARK: 合并与变基

    func integrate(_ kind: GitIntegrationPlan.Kind, _ ref: GitRef) {
        prepare("正在核对提交") { [self] checked in
            guard snapshot.refs.contains(ref) else { throw GitWriteError.changed }
            let plan = try await checked.integrationPlan(kind, target: ref)
            guard !plan.isUpToDate else {
                session.notice = ProjectNotice(.success, "\(branchName) 已包含 \(ref.shortName) 的全部提交")
                return nil
            }
            return integrationPrompt(plan, checked: checked)
        }
    }

    private func integrationPrompt(_ plan: GitIntegrationPlan, checked: GitRepository) -> OperationPrompt {
        let target = plan.target.shortName, isMerge = plan.kind == .merge
        let prompt = OperationPrompt(
            isMerge ? "将 \(target) 合并到当前分支 \(branchName)？" : "将当前分支 \(branchName) 变基到 \(target)？",
            confirm: isMerge ? "合并" : "变基") { [session] _ in
                session.perform(isMerge ? "正在合并" : "正在变基", checking: checked) {
                    Self.notice(try await $0.perform(plan), isMerge ? "已将 \(target) 合并到当前分支" : "已变基到 \(target)")
                }
            }
        prompt.facts = [("项目", session.name), ("来源", isMerge ? "\(target)（\(plan.target.commit.prefix(8))）" : branchName),
                        ("目标", isMerge ? branchName : "\(target)（\(plan.target.commit.prefix(8))）"), (isMerge ? "将并入" : "将重写", "\(plan.count) 个提交")]
        prompt.commits = plan.commits
        prompt.total = plan.count
        prompt.warnings.append(isMerge ? "更新当前分支和工作区，保留两侧历史。" : "在目标版本上重新应用本地提交，重写提交编号。")
        if plan.dirtyFiles > 0 {
            prompt.warnings.append(isMerge
                ? "有 \(plan.dirtyFiles) 个文件尚未提交。如果合并会覆盖它们，Git 将拒绝执行。"
                : "有 \(plan.dirtyFiles) 个文件尚未提交，通常需要先提交才能变基。")
        }
        if plan.published > 0 {
            prompt.warnings.append("其中 \(plan.published) 个提交已推送。重写后本地与远程会分叉，本应用不会强制推送。")
        }
        if plan.merges > 0 { prompt.warnings.append("其中 \(plan.merges) 个合并提交会被展开为线性历史。") }
        return prompt
    }

    private static func notice(_ result: GitIntegrationResult, _ success: String) -> ProjectNotice {
        result == .completed ? ProjectNotice(.success, success) : ProjectNotice(.attention, "有冲突需要处理，全部解决后再继续")
    }

    func continueOperation() {
        guard let operation = snapshot.operation else { return }
        guard session.conflicts == 0 else {
            session.notice = ProjectNotice(.attention, "请先处理剩余冲突，逐个标记已解决")
            return
        }
        let name = GitText.name(operation.kind)
        confirmOperation("继续\(name)？", action: "继续", destructive: false,
                         warning: "使用当前暂存的结果继续\(name)。如再次遇到冲突，将停在下一处。") {
            Self.notice(try await $0.continueOperation(operation), "\(name)已完成")
        }
    }

    func skipCommit() {
        guard let operation = snapshot.operation, operation.kind != .merge else { return }
        confirmOperation("跳过当前提交？", action: "跳过", warning: "此提交的改动不会进入结果。已对它做的冲突处理也会丢弃。") {
            Self.notice(try await $0.skipCommit(operation), "已跳过该提交，\(GitText.name(operation.kind))已结束")
        }
    }

    func abortOperation() {
        guard let operation = snapshot.operation else { return }
        let name = GitText.name(operation.kind)
        confirmOperation("中止\(name)？", action: "中止", warning: "将回到操作开始前的提交。期间解决的冲突和对受控文件的修改可能丢弃。") {
            try await $0.abortOperation(operation)
            return ProjectNotice(.success, "已中止\(name)，请核对工作区")
        }
    }

    private func confirmOperation(_ title: String, action: String, destructive: Bool = true, warning: String,
                                  perform: @escaping @MainActor (GitRepository) async throws -> ProjectNotice?) {
        guard let description = GitText.operation(snapshot) else { return }
        prepare { [session] checked in
            let prompt = OperationPrompt(title, confirm: action) { _ in
                session.perform("正在\(action)", checking: checked, perform)
            }
            let staged = session.status?.changes(in: .staged).count ?? 0
            prompt.facts = [("当前", description), ("已暂存", "\(staged) 个文件"), ("剩余冲突", "\(session.conflicts) 个文件")]
            prompt.warnings = [warning]
            prompt.isDestructive = destructive
            return prompt
        }
    }

    // MARK: 冲突文件

    func resolve(_ change: GitFileChange, using side: GitConflictSide) {
        let sides = GitText.sides(snapshot), name = side == .ours ? sides.ours : sides.theirs
        let deletes = (side == .ours ? ["DU", "UA", "DD"] : ["UD", "AU", "DD"]).contains(change.conflictCode ?? "")
        confirmConflict(change) { [session] checked in
            let prompt = OperationPrompt("整份采用“\(name)”？", confirm: deletes ? "删除文件" : "采用并标记") { _ in
                session.perform("正在解决冲突", checking: checked) {
                    try await $0.resolve(change, using: side)
                    return ProjectNotice(.success, "已采用\(name)，并标记为已解决")
                }
            }
            prompt.warnings = [deletes ? "该方已删除此文件，采用后文件会从工作区删除。" : "工作区中的当前内容会被替换，包括手工处理的部分。结果将暂存。"]
            prompt.isDestructive = true
            return prompt
        }
    }

    func markResolved(_ change: GitFileChange) {
        confirmConflict(change) { [session] checked in
            let markers = await Task.detached { checked.containsConflictMarkers(change) }.value
            let prompt = OperationPrompt(markers ? "文件中仍有冲突标记" : "将当前结果标记为已解决？",
                                         confirm: markers ? "仍然标记" : "标记为已解决") { _ in
                session.perform("正在标记", checking: checked) {
                    try await $0.markResolved(change)
                    return ProjectNotice(.success, "已暂存工作区结果，标记为已解决")
                }
            }
            prompt.warnings = [markers ? "内容中仍有冲突标记。建议取消并编辑文件，保存后再标记。" : "将当前工作区版本暂存。若文件已删除，将保留删除结果。"]
            prompt.isDestructive = markers
            return prompt
        }
    }

    func restoreConflict(_ change: GitFileChange) {
        confirmConflict(change) { [session] checked in
            let prompt = OperationPrompt("重新生成冲突内容？", confirm: "重新生成") { _ in
                session.perform("正在恢复", checking: checked) {
                    try await $0.restoreConflict(change)
                    return ProjectNotice(.attention, "已重新生成冲突内容，请核对并编辑结果")
                }
            }
            prompt.warnings = ["对此文件的手工处理会丢弃，恢复为带冲突标记的初始内容。"]
            prompt.isDestructive = true
            return prompt
        }
    }

    private func confirmConflict(_ change: GitFileChange, build: @escaping @MainActor (GitRepository) async -> OperationPrompt) {
        prepare { [session] checked in
            guard session.status?.changes.contains(change) == true else { throw GitWriteError.changed }
            let prompt = await build(checked)
            prompt.facts = [("文件", change.path), ("剩余冲突", "\(session.conflicts) 个文件")]
            return prompt
        }
    }
}
