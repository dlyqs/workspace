import CryptoKit
import Foundation

/// 同一仓库的写操作依次执行。多个工作树共用引用，因此按公共目录排队。
public actor GitWriteGate {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var gates: [String: GitWriteGate] = [:]

    static func shared(for directory: URL) -> GitWriteGate {
        lock.withLock {
            if let gate = gates[directory.path] { return gate }
            let gate = GitWriteGate()
            gates[directory.path] = gate
            return gate
        }
    }

    private var tail: Task<Void, Never>?

    func run<Result: Sendable>(_ body: @escaping @Sendable () async throws -> Result) async throws -> Result {
        let previous = tail
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await body()
        }
        tail = Task { _ = try? await task.value }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}

public enum GitWriteError: Error, Equatable, Sendable {
    /// 用户看到的内容已被外部改动，需要重新核对。
    case changed
    case nothingSelected
    case ambiguousSelection
    /// 只选中了部分暂存文件的未暂存内容，提交会连带已暂存的部分。
    case partialSelection([String])
    /// 合并或变基期间只能提交全部已暂存内容。
    case operationInProgress
    case invalidBranchName
    case noRemote
    case noUpstream
    case detached
    case unresolved([String])
}

public struct GitCommitResult: Equatable, Sendable {
    public var commit: String
    /// 提交已成功，但未能同步暂存区。通常是其他程序正占用索引。
    public var indexIsStale: Bool
}

public enum GitPullResult: Equatable, Sendable {
    case upToDate, fastForwarded
    /// 本地与上游各有新提交，由用户选择合并或变基。
    case diverged(upstream: String, ahead: Int, behind: Int)
}

public struct GitPushPlan: Equatable, Sendable {
    public var branch: String
    public var remote: String
    public var remoteBranch: String
    public var createsRemoteBranch: Bool
    public var setsUpstream: Bool
    public var count: Int
    /// 最近的若干条，供核对。
    public var commits: [GitCommit]
    /// 用户核对时的分支位置。
    public var tip: String
    let remoteTip: String?
    let configuration: SHA256.Digest

    public func sameDestination(as other: Self) -> Bool {
        branch == other.branch && remote == other.remote && remoteBranch == other.remoteBranch
            && remoteTip == other.remoteTip && setsUpstream == other.setsUpstream && configuration == other.configuration
    }

    public var destination: String { "\(remote)/\(remoteBranch)" }
}

public extension GitRepository {
    /// 写操作可能触发钩子、签名和网络传输，时间不可预估，由用户取消。
    private static var writeLimit: Duration { .seconds(3600) }

    internal func exclusively<Result: Sendable>(_ body: @escaping @Sendable () async throws -> Result) async throws -> Result {
        precondition(isTrusted)
        return try await GitWriteGate.shared(for: commonDirectory).run {
            try await validateWrite()
            return try await body()
        }
    }

    @discardableResult
    internal func write(_ arguments: [String], input: Data? = nil, literalPaths: Bool = false, index: URL? = nil,
                        accepts: Set<Int32> = [0]) async throws -> GitOutput {
        try await client.run(arguments, in: worktree, access: .write, input: input, literalPaths: literalPaths,
                             index: index, accepts: accepts, timeout: Self.writeLimit)
    }

    internal func write(_ arguments: [String], paths: [String], index: URL? = nil) async throws {
        guard !paths.isEmpty else { return }
        let input = Data(paths.flatMap { Array($0.utf8) + [0] })
        try await write(arguments + ["--pathspec-from-file=-", "--pathspec-file-nul"], input: input, literalPaths: true, index: index)
    }

    // MARK: 暂存

    func stage(_ changes: [GitFileChange]) async throws {
        let paths = changes.flatMap(\.paths)
        try await exclusively { try await write(["add", "-A"], paths: paths) }
    }

    func unstage(_ changes: [GitFileChange]) async throws {
        let paths = changes.flatMap(\.paths)
        try await exclusively { try await write(["reset", "-q"], paths: paths) }
    }

    // MARK: 提交

    /// 提交选中的条目。已暂存条目取暂存区内容，其余取工作树内容。
    /// 未选中的暂存内容（包括部分暂存）原样保留。
    func commit(_ selection: [GitFileChange], message: String, expectedHead: String?, preview: GitCommitPreview? = nil) async throws -> GitCommitResult {
        try await exclusively {
            let status = try await status(), operation = GitOperation.read(gitDirectory)
            let selected = Set(selection)
            guard !status.isTruncated, status.head == expectedHead, selected.isSubset(of: status.changes) else { throw GitWriteError.changed }
            guard status.changes(in: .conflicted).isEmpty else {
                throw GitWriteError.unresolved(status.changes(in: .conflicted).map(\.path))
            }
            let staged = status.changes(in: .staged)
            let kept = staged.filter { !selected.contains($0) }
            let working = selection.filter { $0.area != .staged }
            let input = Data(message.utf8)
            if kept.isEmpty, working.isEmpty {
                guard !staged.isEmpty || operation?.kind == .merge else { throw GitWriteError.nothingSelected }
                try await preview?.validateIndex(self, index: nil)
                try await write(["commit", "-q", "-F", "-"], input: input)
                return GitCommitResult(commit: try await head(), indexIsStale: false)
            }
            guard operation == nil else { throw GitWriteError.operationInProgress }
            guard !selected.isEmpty else { throw GitWriteError.nothingSelected }
            let keptPaths = Set(kept.flatMap(\.paths))
            let mixed = working.map(\.path).filter(keptPaths.contains)
            guard mixed.isEmpty else { throw GitWriteError.partialSelection(mixed) }

            // 在索引副本中组合出要提交的内容，失败时真实索引不受影响。
            let index = gitDirectory.appendingPathComponent("workspace-index-\(UUID().uuidString)")
            defer {
                try? FileManager.default.removeItem(at: index)
                try? FileManager.default.removeItem(at: index.appendingPathExtension("lock"))
            }
            let original = gitDirectory.appendingPathComponent("index")
            let originalStamp = try GitWriteCheck.Stamp(original.path)
            if FileManager.default.fileExists(atPath: original.path) { try FileManager.default.copyItem(at: original, to: index) }
            try await composeIndex(index, keptPaths: keptPaths, working: working)
            try await preview?.validateIndex(self, index: index)
            try await write(["commit", "-q", "-F", "-"], input: input, index: index)

            // 提交已完成，此后的失败不能报告为提交失败。
            let commit = try await head()
            do {
                // 钩子可能改动了提交内容，因此以实际提交的文件为准。
                let committed = try await files(of: commit, parent: expectedHead).flatMap(\.paths)
                let paths = Set(committed).union(selection.flatMap(\.paths)).subtracting(keptPaths)
                // 真实索引不在提交副本的锁内。钩子运行期间其他程序可能又做了暂存。
                guard try GitWriteCheck.Stamp(original.path) == originalStamp, try await head() == commit else {
                    return GitCommitResult(commit: commit, indexIsStale: true)
                }
                try await write(["reset", "-q"], paths: Array(paths))
                return GitCommitResult(commit: commit, indexIsStale: false)
            } catch {
                return GitCommitResult(commit: commit, indexIsStale: true)
            }
        }
    }

    private func head() async throws -> String {
        try await client.run(["rev-parse", "--verify", "HEAD"], in: worktree, access: .read).line
    }

    // MARK: 分支

    func validateBranchName(_ name: String) async throws {
        guard !name.isEmpty, !name.hasPrefix("-"),
              try await client.run(["check-ref-format", "--branch", name], in: worktree, access: .read, accepts: [0, 1, 128]).status == 0,
              // `--branch` 会展开 @{-1} 之类的写法。
              !name.contains("@{") else { throw GitWriteError.invalidBranchName }
    }

    func switchTo(_ ref: GitRef) async throws {
        _ = try await exclusively {
            switch ref.kind {
            case .local: try await write(["switch", "-q", "--no-guess", ref.shortName])
            case .remote: try await write(["switch", "-q", "--track", ref.shortName])
            case .tag: try await write(["switch", "-q", "--detach", ref.name])
            }
        }
    }

    /// 从指定位置新建分支。从远程分支新建时由 Git 按用户配置决定是否跟踪。
    func createBranch(_ name: String, at start: String?, switching: Bool) async throws {
        try await validateBranchName(name)
        _ = try await exclusively {
            let source = [start].compactMap { $0 }
            try await write(switching ? ["switch", "-q", "-c", name] + source : ["branch", name] + source)
        }
    }

    // MARK: 同步

    func fetch() async throws {
        guard try await !remotes().isEmpty else { throw GitWriteError.noRemote }
        _ = try await exclusively { try await write(["fetch", "-q", "--all"]) }
    }

    private func remotes() async throws -> [String] {
        try await client.run(["remote"], in: worktree, access: .read).line.split(separator: "\n").map(String.init)
    }

    /// 只快进。分叉时不改动任何内容，返回两侧的提交数量。
    func pull() async throws -> GitPullResult {
        try await exclusively {
            guard let branch = try await snapshot().branch else { throw GitWriteError.detached }
            guard let remote = try await config("branch.\(branch).remote"), try await config("branch.\(branch).merge") != nil else {
                throw GitWriteError.noUpstream
            }
            if remote != "." { try await write(["fetch", "-q", "--", remote]) }
            let latest = try await snapshot()
            if let check = writeCheck {
                guard latest.branch == branch, latest.head == check.snapshot.head, latest.operation == nil,
                      latest.currentRef?.upstream == check.snapshot.currentRef?.upstream,
                      try await destinationConfiguration() == check.configuration,
                      try await status().changes == check.status.changes,
                      try GitWriteCheck.stamps(self, check.status) == check.files else { throw GitWriteError.changed }
            }
            guard latest.branch == branch, let ref = latest.currentRef, let upstream = ref.upstream, !ref.upstreamGone else {
                throw GitWriteError.noUpstream
            }
            if ref.behind == 0 { return .upToDate }
            if ref.ahead > 0 { return .diverged(upstream: upstream, ahead: ref.ahead, behind: ref.behind) }
            guard let target = latest.refs.first(where: { $0.name == upstream }) else { throw GitWriteError.noUpstream }
            try await write(["merge", "-q", "--ff-only", target.commit])
            return .fastForwarded
        }
    }

    /// 确定推送目标。上游名称与本地分支不同时改为推送到同名远程分支，避免误推到 main 等共享分支。
    func pushPlan() async throws -> GitPushPlan {
        let snapshot = try await snapshot()
        guard let branch = snapshot.branch, let ref = snapshot.currentRef else { throw GitWriteError.detached }
        guard !snapshot.remotes.isEmpty else { throw GitWriteError.noRemote }
        let tracked = try await config("branch.\(branch).remote"), merge = try await config("branch.\(branch).merge")
        var remote = try await config("branch.\(branch).pushRemote")
        if remote == nil { remote = try await config("remote.pushDefault") }
        if remote == nil, tracked != "." { remote = tracked }
        let target = remote ?? (snapshot.remotes.contains("origin") ? "origin" : snapshot.remotes[0])
        var destination = branch
        if target == tracked, let merge, ["upstream", "tracking"].contains(try await config("push.default") ?? "") {
            destination = GitRef.short(merge)
        }
        let existing = snapshot.refs.first { $0.name == "refs/remotes/\(target)/\(destination)" }
        let range = existing.map { ["^\($0.commit)", ref.commit] } ?? [ref.commit, "--not", "--remotes=\(target)"]
        let count = try await count(range)
        let commits = try await client.run(
            ["log", "-z", "--format=\(GitCommit.format)", "--encoding=UTF-8", "--no-show-signature", "--no-patch", "--max-count=20"] + range,
            in: worktree, access: .read)
        return GitPushPlan(branch: branch, remote: target, remoteBranch: destination, createsRemoteBranch: existing == nil,
                           setsUpstream: merge == nil, count: count, commits: GitCommit.parse(commits.fields), tip: ref.commit,
                           remoteTip: existing?.commit, configuration: try await destinationConfiguration())
    }

    /// 只推送核对过的提交，从不强制。
    func push(_ plan: GitPushPlan) async throws {
        try await exclusively {
            guard try await pushPlan() == plan else { throw GitWriteError.changed }
            try await write(["push", "-q"] + (plan.setsUpstream ? ["-u"] : [])
                + ["--", plan.remote, "refs/heads/\(plan.branch):refs/heads/\(plan.remoteBranch)"])
        }
    }
}
