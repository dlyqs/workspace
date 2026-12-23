import Foundation

/// 合并或变基前供用户核对的影响范围。
public struct GitIntegrationPlan: Equatable, Sendable {
    public enum Kind: Sendable { case merge, rebase }

    public var kind: Kind
    public var target: GitRef
    public var branch: String?
    public var head: String
    /// 合并时为将并入的提交，变基时为将重写的提交。
    public var count: Int
    public var commits: [GitCommit]
    public var behind: Int
    /// 将重写的提交中，已存在于远程分支的数量。
    public var published: Int
    /// 变基会展开的合并提交。
    public var merges: Int
    public var dirtyFiles: Int

    public var isUpToDate: Bool { kind == .merge ? count == 0 : behind == 0 }
    public var isFastForward: Bool { kind == .rebase && count == 0 }
}

public enum GitIntegrationResult: Equatable, Sendable {
    case completed
    /// 已停在需要用户处理的位置。
    case stopped
}

public enum GitConflictSide: Sendable { case ours, theirs }

public struct GitConflictContents: Equatable, Sendable {
    public struct Version: Equatable, Sendable {
        public var text: String
        public var isBinary: Bool
        public var isTruncated: Bool
    }

    /// nil 表示该方已删除此文件。
    public var ours: Version?
    public var theirs: Version?
    public var result: Version?
}

public extension GitRepository {
    func integrationPlan(_ kind: GitIntegrationPlan.Kind, target: GitRef) async throws -> GitIntegrationPlan {
        let snapshot = try await snapshot(), status = try await status()
        guard let head = snapshot.head, let current = snapshot.refs.first(where: { $0.name == target.name }) else { throw GitWriteError.changed }
        let incoming = ["^\(head)", current.commit], outgoing = ["^\(current.commit)", head]
        let range = kind == .merge ? incoming : outgoing
        let commits = try await client.run(
            ["log", "-z", "--format=\(GitCommit.format)", "--encoding=UTF-8", "--no-show-signature", "--no-patch", "--max-count=20"] + range,
            in: worktree, access: .read)
        let count = try await count(range)
        let unpublished = kind == .rebase ? try await self.count(outgoing + ["--not", "--remotes"]) : count
        return GitIntegrationPlan(
            kind: kind, target: current, branch: snapshot.branch, head: head, count: count, commits: GitCommit.parse(commits.fields),
            behind: try await self.count(incoming), published: count - unpublished,
            merges: kind == .rebase ? try await self.count(["--merges"] + outgoing) : 0,
            dirtyFiles: Set(status.changes.filter { $0.area != .untracked }.map(\.path)).count)
    }

    func perform(_ plan: GitIntegrationPlan) async throws -> GitIntegrationResult {
        try await exclusively {
            guard GitOperation.read(gitDirectory) == nil else { throw GitWriteError.operationInProgress }
            let snapshot = try await snapshot()
            guard snapshot.head == plan.head, snapshot.branch == plan.branch,
                  snapshot.refs.contains(where: { $0.name == plan.target.name && $0.commit == plan.target.commit }) else { throw GitWriteError.changed }
            // 短名称使合并消息可读，有歧义时才用完整名称。
            let short = plan.target.shortName
            let resolved = try await client.run(["rev-parse", "--symbolic-full-name", short], in: worktree, access: .read, accepts: [0, 1, 128]).line
            let name = resolved == plan.target.name ? short : plan.target.name
            return try await integrate(plan.kind == .merge ? ["merge", "-q", "--no-edit", name] : ["rebase", "-q", name])
        }
    }

    /// 以非零状态退出时，仓库中仍有未完成的操作说明是冲突，否则是真正的失败。
    private func integrate(_ arguments: [String]) async throws -> GitIntegrationResult {
        do {
            try await write(arguments)
        } catch let failure as GitFailure {
            guard GitOperation.read(gitDirectory) != nil else { throw failure }
            guard try await !status().changes(in: .conflicted).isEmpty else { throw failure }
            return .stopped
        }
        return GitOperation.read(gitDirectory) == nil ? .completed : .stopped
    }

    func continueOperation(_ expected: GitOperation) async throws -> GitIntegrationResult {
        try await exclusively {
            try check(expected)
            let conflicts = try await status().changes(in: .conflicted)
            guard conflicts.isEmpty else { throw GitWriteError.unresolved(conflicts.map(\.path)) }
            return try await integrate([expected.kind.command, "--continue"])
        }
    }

    /// 放弃当前正在重放的提交，继续其余提交。
    func skipCommit(_ expected: GitOperation) async throws -> GitIntegrationResult {
        try await exclusively {
            try check(expected)
            return try await integrate([expected.kind.command, "--skip"])
        }
    }

    func abortOperation(_ expected: GitOperation) async throws {
        try await exclusively {
            try check(expected)
            try await write([expected.kind.command, "--abort"])
        }
    }

    /// 界面显示的操作可能已在终端中结束，并开始了另一次。
    private func check(_ expected: GitOperation) throws {
        guard GitOperation.read(gitDirectory) == expected else { throw GitWriteError.changed }
    }

    // MARK: 冲突文件

    func conflict(_ change: GitFileChange, limit: Int = previewLimit) async throws -> GitConflictContents {
        async let ours = stage(2, of: change, limit: limit)
        async let theirs = stage(3, of: change, limit: limit)
        let url = worktree.appendingPathComponent(change.path)
        var result: GitConflictContents.Version?
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            result = Self.version((try? handle.read(upToCount: limit)) ?? Data(), limit: limit)
        }
        return GitConflictContents(ours: try await ours, theirs: try await theirs, result: result)
    }

    private func stage(_ number: Int, of change: GitFileChange, limit: Int) async throws -> GitConflictContents.Version? {
        guard Self.hasStage(number, code: change.conflictCode) else { return nil }
        let output = try await client.run(["cat-file", "blob", ":\(number):\(change.path)"], in: worktree, access: .read, limit: limit)
        return Self.version(output.data, limit: limit)
    }

    private static func version(_ data: Data, limit: Int) -> GitConflictContents.Version {
        let binary = data.prefix(8192).contains(0)
        return .init(text: binary ? "" : String(decoding: data, as: UTF8.self), isBinary: binary, isTruncated: data.count >= limit)
    }

    private static func hasStage(_ number: Int, code: String?) -> Bool {
        switch code {
        case "UU", "AA": true
        case "AU", "UD": number == 2
        case "UA", "DU": number == 3
        default: false
        }
    }

    /// 整份采用一方的内容并标记为已解决。该方已删除文件时删除此文件。
    func resolve(_ change: GitFileChange, using side: GitConflictSide) async throws {
        try await exclusively {
            try await check(change)
            if Self.hasStage(side == .ours ? 2 : 3, code: change.conflictCode) {
                try await write(["checkout", "-q", side == .ours ? "--ours" : "--theirs", "--", change.path], literalPaths: true)
                try await write(["add", "-A", "--", change.path], literalPaths: true)
            } else {
                try await write(["rm", "-q", "-f", "--ignore-unmatch", "--", change.path], literalPaths: true)
            }
        }
    }

    /// 以工作树中的当前内容作为结果。
    func markResolved(_ change: GitFileChange) async throws {
        try await exclusively {
            try await check(change)
            try await write(["add", "-A", "--", change.path], literalPaths: true)
        }
    }

    /// 丢弃对此文件的手工处理，重新生成带标记的冲突内容。
    func restoreConflict(_ change: GitFileChange) async throws {
        _ = try await exclusively { try await write(["checkout", "-q", "-m", "--", change.path], literalPaths: true) }
    }

    func containsConflictMarkers(_ change: GitFileChange) -> Bool {
        guard let data = try? Data(contentsOf: worktree.appendingPathComponent(change.path), options: .mappedIfSafe) else { return false }
        return data.starts(with: Data("<<<<<<< ".utf8)) || data.range(of: Data("\n<<<<<<< ".utf8)) != nil
            || data.range(of: Data("\n>>>>>>> ".utf8)) != nil
    }

    private func check(_ change: GitFileChange) async throws {
        guard try await status().changes.contains(change) else { throw GitWriteError.changed }
    }
}
