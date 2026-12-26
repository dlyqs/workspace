import Foundation
import GitKit
import WorkspaceCore

/// 错误与状态的中文说明。
enum GitText {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        // 固定格式须配固定区域，否则会受系统的历法和 12 小时制设置影响。
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    /// 提交时间，列表与详情使用同一格式。
    static func time(_ date: Date) -> String { formatter.string(from: date) }

    /// 分支名。变基等操作进行中时取原分支。
    static func branch(_ snapshot: GitSnapshot) -> String {
        if let name = snapshot.operation?.branch ?? snapshot.branch { return name }
        return snapshot.head.map { "游离 \($0.prefix(8))" } ?? "尚无提交"
    }

    @MainActor static func syncStatus(_ session: ProjectSession) -> String {
        let read = session.refsReadAt.map { "本地读取 " + time($0) } ?? "尚未读取引用"
        guard let ref = session.snapshot.currentRef, let upstream = ref.upstream else { return "\(read) · 远程状态未知" }
        guard !ref.upstreamGone else { return "\(read) · 找不到上游，请获取后核对" }
        let counts = "领先 \(ref.ahead) · 落后 \(ref.behind)"
        if upstream.hasPrefix("refs/heads/") { return "\(counts) · 本地上游\n\(read)" }
        let latest = session.fetchedAt.map { "上次获取 " + time($0) } ?? "远程实时状态未知"
        return "\(counts)（本地记录）\n\(read) · \(latest)"
    }

    static func upstreamName(_ name: String) -> String {
        for prefix in ["refs/remotes/", "refs/heads/"] where name.hasPrefix(prefix) { return String(name.dropFirst(prefix.count)) }
        return name
    }

    static func describe(_ error: any Error) -> ProjectNotice {
        switch error {
        case is CancellationError: return ProjectNotice(.attention, "已取消，当前显示的是仓库实际状态")
        case is DeadlineExceeded: return ProjectNotice(.problem, "Git 长时间没有响应，已停止")
        case let error as GitWriteError: return ProjectNotice(.attention, describe(error))
        case let failure as GitFailure:
            let title = switch failure.reason {
            case .notRepository: "此目录不是 Git 仓库"
            case .unsafeOwnership: "仓库属于其他用户，Git 拒绝读取"
            case .locked: "其他程序正在使用此仓库，请稍后重试"
            case .identityMissing: "尚未设置提交者。请在终端用 git config 设置 user.name 和 user.email"
            case .authentication: "远程仓库拒绝了登录。请先在终端完成一次登录或检查 SSH 密钥"
            case .hostKey: "无法确认远程主机身份。请先在终端连接一次并核对指纹"
            case .network: "无法连接远程仓库，请检查网络"
            case .rejected: "远程拒绝推送。请检查接收规则或获取最新引用后核对分叉"
            case .wouldOverwrite: "未提交的改动会被覆盖，操作没有执行。请先提交这些文件"
            case .dirty: "有尚未提交的改动，操作没有执行。请先提交"
            case .unmerged: "还有未解决的冲突"
            case .other: "Git \(failure.command) 失败，请核对下方原因和仓库状态后重试"
            }
            return ProjectNotice(.problem, title, details: failure.details.isEmpty ? nil : failure.details)
        default: return ProjectNotice(.problem, "操作失败，请重试", details: error.localizedDescription)
        }
    }

    private static func describe(_ error: GitWriteError) -> String {
        switch error {
        case .changed: "仓库内容已变化，操作没有执行。请重新核对"
        case .nothingSelected: "所选版本没有可提交的差异，请重新勾选"
        case .ambiguousSelection: "所选内容相互抵消或路径有重叠，请分别暂存后重新核对"
        case let .partialSelection(paths): "\(paths[0]) 已有部分暂存内容，需要一起提交"
        case .operationInProgress: "请先完成或中止当前的合并或变基"
        case .invalidBranchName: "分支名称无效。不能包含空格、~、^、: 或连续的点，也不能以 - 开头"
        case .noRemote: "此仓库没有远程地址"
        case .noUpstream: "当前分支没有上游，请先推送"
        case .detached: "当前不在任何分支上"
        case let .unresolved(paths): "还有 \(paths.count) 个文件的冲突未解决"
        }
    }

    static func name(_ kind: GitFileChange.Kind) -> String {
        switch kind {
        case .added: "新增"
        case .modified: "修改"
        case .deleted: "删除"
        case .renamed: "重命名"
        case .copied: "复制"
        case .typeChanged: "类型变化"
        case .conflicted: "冲突"
        }
    }

    static func letter(_ change: GitFileChange) -> String {
        if change.area == .untracked { return "?" }
        return switch change.kind {
        case .added: "A"
        case .modified: "M"
        case .deleted: "D"
        case .renamed: "R"
        case .copied: "C"
        case .typeChanged: "T"
        case .conflicted: "!"
        }
    }

    static func name(_ area: GitFileChange.Area) -> String {
        switch area {
        case .conflicted: "冲突"
        case .staged: "已暂存"
        case .unstaged: "未暂存"
        case .untracked: "未跟踪"
        }
    }

    static func name(_ kind: GitOperation.Kind) -> String {
        switch kind {
        case .merge: "合并"
        case .rebase: "变基"
        case .cherryPick: "拣选"
        case .revert: "还原提交"
        case .applyPatches: "应用补丁"
        }
    }

    static func conflict(_ code: String?) -> String {
        switch code {
        case "UU": "双方都修改了"
        case "AA": "双方都新增了"
        case "DD": "双方都删除了"
        case "UD": "左侧修改，右侧删除"
        case "DU": "左侧删除，右侧修改"
        case "AU": "仅左侧新增"
        case "UA": "仅右侧新增"
        default: "冲突"
        }
    }

    /// 冲突两侧的实际含义。变基时 Git 的 ours 是目标分支，与直觉相反，因此不直接使用这两个词。
    static func sides(_ snapshot: GitSnapshot) -> (ours: String, theirs: String) {
        let target = snapshot.operation?.target.map { label($0, in: snapshot) }
        switch snapshot.operation?.kind {
        case .rebase, .applyPatches:
            let actual = snapshot.head.map { String($0.prefix(8)) } ?? "当前结果"
            let replay = snapshot.replaying.map { " " + String($0.prefix(8)) } ?? ""
            return ("目标 \(target ?? "分支") 上的 \(actual)", "重放 \(snapshot.operation?.branch ?? "提交")\(replay)")
        case .cherryPick, .revert:
            return ("当前分支", "提交 \(target ?? "")")
        default:
            return ("当前分支" + (snapshot.branch.map { " \($0)" } ?? ""), "并入的 \(target ?? "提交")")
        }
    }

    static func label(_ commit: String, in snapshot: GitSnapshot) -> String {
        let refs = snapshot.refs.filter { $0.commit == commit && $0.kind != .tag }
        return refs.count == 1 ? refs[0].shortName : String(commit.prefix(8))
    }

    static func operation(_ snapshot: GitSnapshot) -> String? {
        guard let operation = snapshot.operation else { return nil }
        var text = "正在\(name(operation.kind))"
        if let target = operation.target.map({ label($0, in: snapshot) }) {
            switch operation.kind {
            case .rebase: text = "正在将 \(operation.branch ?? "提交") 变基到 \(target)"
            case .merge: text = "正在将 \(target) 合并到 \(snapshot.branch ?? "当前提交")"
            default: break
            }
        }
        if let step = operation.step, let total = operation.total { text += "（第 \(step) 个，共 \(total) 个提交）" }
        return text
    }
}
