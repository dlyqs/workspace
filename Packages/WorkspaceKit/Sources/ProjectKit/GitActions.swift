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

    // MARK: 暂存与提交

    func stage(_ changes: [GitFileChange]) {
        let partial = changes.filter { session.commit.partiallyStaged.contains($0.path) }
        replaceStaged(partial, title: "用工作树内容覆盖已暂存的部分？", confirm: "暂存全部") { [session] in
            session.perform("正在暂存") { try await $0.stage(changes); return nil }
        }
    }

    func unstage(_ changes: [GitFileChange]) {
        let partial = changes.filter { session.commit.partiallyStaged.contains($0.path) }
        replaceStaged(partial, title: "取消暂存？", confirm: "取消暂存") { [session] in
            session.perform("正在取消暂存") { try await $0.unstage(changes); return nil }
        }
    }

    private func replaceStaged(_ partial: [GitFileChange], title: String, confirm: String, then action: @escaping @MainActor () -> Void) {
        guard !partial.isEmpty else { return action() }
        let prompt = OperationPrompt(title, confirm: confirm) { _ in action() }
        prompt.warnings = ["\(partial.map(\.path).joined(separator: "、")) 只暂存了一部分。工作树文件不会改变，但已挑选的部分暂存无法恢复。"]
        prompt.isDestructive = true
        present(prompt)
    }

    var canCommit: Bool {
        session.canStartOperation && !session.commit.selection.isEmpty
            && !session.commit.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func commit() {
        guard canCommit else { return }
        session.perform("正在提交") { [self] in
            let result = try await self.commit(in: $0)
            return result.indexIsStale ? Self.staleIndex : ProjectNotice(.success, "已提交 \(result.commit.prefix(8))")
        }
    }

    private static let staleIndex = ProjectNotice(.attention, "提交已完成，但暂存区未能同步。请先结束占用仓库的程序，再取消暂存这些文件")

    private func commit(in repository: GitRepository) async throws -> GitCommitResult {
        guard let status = session.status else { throw GitWriteError.changed }
        let result = try await repository.commit(session.commit.selected(in: status), message: session.commit.message, expectedHead: status.head)
        // 只有确实提交成功才清空消息。
        session.commit.message = ""
        return result
    }

    /// 先核对推送目标，再依次提交和推送。提交成功而推送失败时，只需重试推送。
    func commitAndPush() {
        guard canCommit, let status = session.status else { return }
        let files = session.commit.selected(in: status).count
        session.perform("正在核对推送目标", refreshes: false) { [self] repository in
            let plan = try await repository.pushPlan()
            let prompt = pushPrompt(plan, title: "提交并推送？", confirm: "提交并推送") { [self] in
                session.perform("正在提交") { [self] repository in
                    let result = try await commit(in: repository)
                    session.updateActivity("正在推送")
                    do {
                        let latest = try await repository.pushPlan()
                        guard latest.destination == plan.destination, latest.branch == plan.branch else { throw GitWriteError.changed }
                        try await repository.push(latest)
                    } catch {
                        var notice = GitText.describe(error)
                        notice.title = "提交已完成，推送失败：\(notice.title)"
                        notice.recovery = ("重试推送", { [self] in push() })
                        return notice
                    }
                    return result.indexIsStale ? Self.staleIndex : ProjectNotice(.success, "已提交并推送到 \(plan.destination)")
                }
            }
            prompt.facts.append(("本次提交", "\(files) 个文件"))
            session.followUp = { [self] in present(prompt) }
            return nil
        }
    }

    // MARK: 同步

    public func fetch() {
        session.perform("正在获取") { try await $0.fetch(); return ProjectNotice(.success, "已获取全部远程更新") }
    }

    public func pull() {
        session.perform("正在拉取") { [self] in
            switch try await $0.pull() {
            case .upToDate: return ProjectNotice(.success, "已是最新")
            case .fastForwarded: return ProjectNotice(.success, "已更新到最新提交")
            case let .diverged(upstream, ahead, behind):
                await session.reload(.all)
                guard let ref = snapshot.refs.first(where: { $0.name == upstream }) else { throw GitWriteError.noUpstream }
                let prompt = OperationPrompt("\(branchName) 与 \(ref.shortName) 已分叉", confirm: "合并") { [self] _ in integrate(.merge, ref) }
                prompt.facts = [("项目", session.name), ("本地独有", "\(ahead) 个提交"), ("远程独有", "\(behind) 个提交")]
                prompt.warnings = ["无法直接快进。合并会保留两侧历史并产生合并提交，变基会把本地提交重写到远程提交之后。"]
                prompt.alternative = ("变基", { [self] in integrate(.rebase, ref) })
                session.followUp = { [self] in present(prompt) }
                return nil
            }
        }
    }

    public func push() {
        session.perform("正在核对推送目标", refreshes: false) { [self] in
            let plan = try await $0.pushPlan()
            guard plan.count > 0 || plan.createsRemoteBranch else { return ProjectNotice(.success, "没有需要推送的提交") }
            let prompt = pushPrompt(plan, title: "推送到 \(plan.destination)？", confirm: "推送") { [self] in
                session.perform("正在推送") { [self] in
                    do { try await $0.push(plan) } catch {
                        var notice = GitText.describe(error)
                        if (error as? GitFailure)?.reason == .rejected { notice.recovery = ("拉取", { [self] in pull() }) }
                        else { notice.recovery = ("重试推送", { [self] in push() }) }
                        return notice
                    }
                    return ProjectNotice(.success, "已推送到 \(plan.destination)")
                }
            }
            session.followUp = { [self] in present(prompt) }
            return nil
        }
    }

    private func pushPrompt(_ plan: GitPushPlan, title: String, confirm: String, perform: @escaping @MainActor () -> Void) -> OperationPrompt {
        let prompt = OperationPrompt(title, confirm: confirm) { _ in perform() }
        prompt.facts = [("项目", session.name), ("来源", plan.branch), ("目标", plan.destination + (plan.createsRemoteBranch ? "（新建）" : ""))]
        prompt.commits = plan.commits
        prompt.total = plan.count
        if plan.setsUpstream { prompt.warnings.append("推送后会将 \(plan.destination) 设为上游。") }
        return prompt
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
        session.perform("正在切换到 \(target.shortName)") { try await $0.switchTo(target); return nil }
    }

    public func createBranch(from ref: GitRef?) {
        let start = ref?.shortName ?? snapshot.branch ?? snapshot.head.map { String($0.prefix(8)) }
        let prompt = OperationPrompt("新建分支", confirm: "新建") { [session] prompt in
            let name = prompt.text.trimmingCharacters(in: .whitespaces), switching = prompt.isOptionOn
            session.perform("正在新建分支") {
                try await $0.createBranch(name, at: ref?.name, switching: switching)
                return ProjectNotice(.success, switching ? "已新建并切换到 \(name)" : "已新建 \(name)")
            }
        }
        prompt.facts = [("项目", session.name), ("起点", start ?? "尚无提交")]
        prompt.fieldLabel = "分支名称"
        prompt.option = "新建后切换到该分支"
        present(prompt)
    }

    // MARK: 合并与变基

    func integrate(_ kind: GitIntegrationPlan.Kind, _ ref: GitRef) {
        session.perform("正在核对提交", refreshes: false) { [self] in
            let plan = try await $0.integrationPlan(kind, target: ref)
            guard !plan.isUpToDate else { return ProjectNotice(.success, "\(branchName) 已包含 \(ref.shortName) 的全部提交") }
            let prompt = integrationPrompt(plan)
            session.followUp = { [self] in present(prompt) }
            return nil
        }
    }

    private func integrationPrompt(_ plan: GitIntegrationPlan) -> OperationPrompt {
        let target = plan.target.shortName, isMerge = plan.kind == .merge
        let prompt = OperationPrompt(
            isMerge ? "将 \(target) 合并到当前分支 \(branchName)？" : "将当前分支 \(branchName) 变基到 \(target)？",
            confirm: isMerge ? "合并" : "变基") { [session] _ in
                session.perform(isMerge ? "正在合并" : "正在变基") {
                    Self.notice(try await $0.perform(plan), isMerge ? "已将 \(target) 合并到当前分支" : "已变基到 \(target)")
                }
            }
        prompt.facts = [("项目", session.name), ("来源", isMerge ? "\(target)（\(plan.target.commit.prefix(8))）" : branchName),
                        ("目标", isMerge ? branchName : "\(target)（\(plan.target.commit.prefix(8))）"), (isMerge ? "将并入" : "将重写", "\(plan.count) 个提交")]
        prompt.commits = plan.commits
        prompt.total = plan.count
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
        session.perform("正在继续") { Self.notice(try await $0.continueOperation(operation), "\(GitText.name(operation.kind))已完成") }
    }

    func skipCommit() {
        guard let operation = snapshot.operation else { return }
        let prompt = OperationPrompt("跳过当前提交？", confirm: "跳过") { [session] _ in
            session.perform("正在跳过") { Self.notice(try await $0.skipCommit(operation), "\(GitText.name(operation.kind))已完成") }
        }
        prompt.warnings = ["此提交的改动不会进入结果。已对它做的冲突处理也会丢弃。"]
        prompt.isDestructive = true
        present(prompt)
    }

    func abortOperation() {
        guard let operation = snapshot.operation else { return }
        let prompt = OperationPrompt("中止\(GitText.name(operation.kind))？", confirm: "中止") { [session] _ in
            session.perform("正在中止") { try await $0.abortOperation(operation); return ProjectNotice(.success, "已恢复到操作开始前") }
        }
        prompt.warnings = ["将回到操作开始前的提交。期间解决的冲突和对受控文件的修改会丢弃。"]
        prompt.isDestructive = true
        present(prompt)
    }

    // MARK: 冲突文件

    func resolve(_ change: GitFileChange, using side: GitConflictSide) {
        let sides = GitText.sides(snapshot), name = side == .ours ? sides.ours : sides.theirs
        let deletes = change.conflictCode == (side == .ours ? "DU" : "UD") || change.conflictCode == "DD"
        let prompt = OperationPrompt("整份采用“\(name)”？", confirm: deletes ? "删除文件" : "采用") { [session] _ in
            session.perform("正在解决冲突") { try await $0.resolve(change, using: side); return nil }
        }
        prompt.facts = [("文件", change.path)]
        prompt.warnings = [deletes ? "该方已删除此文件，采用后文件会从工作树删除。" : "工作树中此文件的当前内容会被替换，包括手工处理的部分。"]
        prompt.isDestructive = true
        present(prompt)
    }

    func markResolved(_ change: GitFileChange) {
        let action: @MainActor () -> Void = { [session] in
            session.perform("正在标记") { try await $0.markResolved(change); return nil }
        }
        guard session.repository?.containsConflictMarkers(change) == true else { return action() }
        let prompt = OperationPrompt("文件中仍有冲突标记", confirm: "仍然标记") { _ in action() }
        prompt.facts = [("文件", change.path)]
        prompt.warnings = ["内容中还有 <<<<<<< 或 >>>>>>> 标记，通常说明冲突没有处理完。"]
        present(prompt)
    }

    func restoreConflict(_ change: GitFileChange) {
        let prompt = OperationPrompt("重新生成冲突内容？", confirm: "重新生成") { [session] _ in
            session.perform("正在恢复") { try await $0.restoreConflict(change); return nil }
        }
        prompt.facts = [("文件", change.path)]
        prompt.warnings = ["对此文件的手工处理会丢弃，恢复为带冲突标记的初始内容。"]
        prompt.isDestructive = true
        present(prompt)
    }
}
