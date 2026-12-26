import Foundation
import WorkspaceCore

/// 工作台使用的仓库只读快照。
public struct GitSnapshot: Equatable, Sendable {
    public var head: String?
    public var branch: String?
    public var refs: [GitRef] = []
    public var remotes: [String] = []
    public var operation: GitOperation?
    public var replaying: String?

    public init() {}

    public var currentRef: GitRef? { branch.flatMap { name in refs.first { $0.name == "refs/heads/\(name)" } } }
    public func refs(_ kind: GitRef.Kind) -> [GitRef] { refs.filter { $0.kind == kind } }

    /// 日志起点。固定为提交编号，翻页期间引用变化不会造成重复或遗漏。
    public func tips(_ scope: GitLogQuery.Scope) -> [String] {
        switch scope {
        case .all:
            var seen = Set<String>()
            return ([head].compactMap { $0 } + refs.map(\.commit)).filter { seen.insert($0).inserted }
        case .head: return [head].compactMap { $0 }
        case let .ref(name): return refs.filter { $0.name == name }.map(\.commit)
        }
    }
}

public struct GitRepository: Sendable {
    public let client: GitClient
    /// 工作树根目录，不一定等于用户打开的文件夹。
    public let worktree: URL
    public let gitDirectory: URL
    public let commonDirectory: URL
    public let isTrusted: Bool

    var writeCheck: GitWriteCheck?

    var access: GitClient.Access { isTrusted ? .read : .restricted }

    /// 目录不在 Git 工作树内时返回 nil。
    public static func open(_ directory: URL, client: GitClient, trusted: Bool) async throws -> GitRepository? {
        func path(_ option: String) async throws -> URL {
            let line = try await client.run(["rev-parse", "--path-format=absolute", option], in: directory, access: .restricted).line
            return URL(fileURLWithPath: line, isDirectory: true)
        }
        do {
            // 裸仓库没有工作树，此命令会失败。
            let worktree = try await path("--show-toplevel")
            return GitRepository(client: client, worktree: worktree, gitDirectory: try await path("--absolute-git-dir"),
                                 commonDirectory: try await path("--git-common-dir"), isTrusted: trusted)
        } catch let failure as GitFailure where failure.reason == .notRepository || failure.details.contains("must be run in a work tree") {
            return nil
        }
    }

    public func trusting() -> GitRepository {
        GitRepository(client: client, worktree: worktree, gitDirectory: gitDirectory, commonDirectory: commonDirectory, isTrusted: true)
    }

    // MARK: 状态与引用

    public func snapshot() async throws -> GitSnapshot {
        async let refs = client.run(["for-each-ref", "--format=\(GitRef.format)", "refs/heads", "refs/remotes", "refs/tags"], in: worktree, access: access)
        async let remotes = client.run(["remote"], in: worktree, access: access)
        async let branch = client.run(["symbolic-ref", "-q", "HEAD"], in: worktree, access: access, accepts: [0, 1])
        async let head = client.run(["rev-parse", "-q", "--verify", "HEAD^{commit}"], in: worktree, access: access, accepts: [0, 1])
        var snapshot = GitSnapshot()
        snapshot.refs = GitRef.parse(try await refs.data)
        snapshot.remotes = try await remotes.line.split(separator: "\n").map(String.init)
        let name = try await branch.line, commit = try await head.line
        snapshot.branch = name.isEmpty ? nil : GitRef.short(name)
        snapshot.head = commit.isEmpty ? nil : commit
        snapshot.operation = GitOperation.read(gitDirectory)
        if snapshot.operation?.kind == .rebase {
            snapshot.replaying = (try? String(contentsOf: gitDirectory.appendingPathComponent("REBASE_HEAD"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return snapshot
    }

    /// 读取工作树状态可能运行仓库配置的过滤程序，因此只用于受信任的项目。
    public func status() async throws -> GitStatus {
        precondition(isTrusted)
        let output = try await client.run(
            ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all", "--renames", "--no-show-stash"], in: worktree, access: .read)
        var status = GitStatus.parse(output.data)
        status.isTruncated = output.isTruncated
        return status
    }

    // MARK: 日志

    public func log(_ query: GitLogQuery, tips: [String], skip: Int, count: Int) async throws -> [GitCommit] {
        guard !tips.isEmpty else { return [] }
        // 默认顺序可以边读边返回。--topo-order 要先遍历全部历史，十万提交需要数秒。
        var arguments = ["log", "-z", "--format=\(GitCommit.format)", "--encoding=UTF-8", "--no-show-signature", "--no-color", "--no-patch",
                         "--skip=\(skip)", "--max-count=\(count)", "--stdin"]
        if query.isFiltered { arguments += ["--regexp-ignore-case", "--fixed-strings"] }
        if !query.author.isEmpty { arguments.append("--author=\(query.author)") }
        if !query.text.isEmpty { arguments.append("--grep=\(query.text)") }
        let output = try await client.run(arguments, in: worktree, access: access, input: Data((tips.joined(separator: "\n") + "\n").utf8))
        let commits = GitCommit.parse(output.fields)
        return query.isFiltered ? commits : commits.childrenFirst()
    }

    /// 关键词是提交编号时直接定位。
    public func commit(matching text: String) async throws -> GitCommit? {
        guard (4...64).contains(text.count), text.allSatisfy(\.isHexDigit) else { return nil }
        let id = try await client.run(["rev-parse", "-q", "--verify", "\(text)^{commit}"], in: worktree, access: access, accepts: [0, 1, 128]).line
        guard !id.isEmpty else { return nil }
        return try await log(GitLogQuery(), tips: [id], skip: 0, count: 1).first
    }

    public func includes(_ commit: String, in tip: String) async throws -> Bool {
        guard GitDiff.objectID(commit) != nil, GitDiff.objectID(tip) != nil else { return false }
        return try await client.run(["merge-base", "--is-ancestor", commit, tip], in: worktree, access: access, accepts: [0, 1]).status == 0
    }

    public func details(_ commit: String) async throws -> GitCommitDetails? {
        let output = try await client.run(
            ["show", "-s", "-z", "--no-show-signature", "--no-color", "--encoding=UTF-8",
             "--format=\(GitCommit.format)%x00%cn%x00%ce%x00%ct%x00%B", commit], in: worktree, access: access, limit: 4 << 20)
        let fields = output.fields
        guard fields.count >= 10, let base = GitCommit.parse(Array(fields[0..<6])).first else { return nil }
        return GitCommitDetails(commit: base, committer: fields[6], committerEmail: fields[7],
                                commitDate: Date(timeIntervalSince1970: Double(fields[8]) ?? 0),
                                message: fields[9].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 提交相对某个父提交改动的文件。合并提交需指明父提交，根提交传 nil。
    public func files(of commit: String, parent: String?) async throws -> [GitFileChange] {
        let output = try await client.run(
            ["diff-tree", "-r", "-z", "-M", "--no-commit-id", "--name-status", "--no-ext-diff"] + (parent.map { [$0, commit] } ?? ["--root", commit]),
            in: worktree, access: access)
        var fields = output.fields.makeIterator(), files: [GitFileChange] = []
        while let code = fields.next(), let first = fields.next() {
            let kind: GitFileChange.Kind = switch code.first {
            case "A": .added
            case "D": .deleted
            case "R": .renamed
            case "C": .copied
            case "T": .typeChanged
            default: .modified
            }
            if kind == .renamed || kind == .copied {
                guard let second = fields.next() else { break }
                files.append(GitFileChange(area: .staged, kind: kind, path: second, originalPath: first))
            } else {
                files.append(GitFileChange(area: .staged, kind: kind, path: first))
            }
        }
        return files
    }

    // MARK: 差异

    public enum DiffSource: Hashable, Sendable {
        case commit(String, parent: String?)
        case workingTree
        /// 候选索引始终与确认时的提交比较，不能跟随外部移动的 HEAD。
        case candidate(parent: String?)
    }

    public static let previewLimit = 1 << 20

    public func diff(_ change: GitFileChange, source: DiffSource, limit: Int = previewLimit) async throws -> GitDiff {
        let format = ["--no-ext-diff", "--no-textconv", "--no-color", "--full-index", "-M", "--submodule=short", "--no-relative", "--unified=3"]
        let paths = ["--", change.path] + [change.originalPath].compactMap { $0 }
        let arguments: [String]
        var accepts: Set<Int32> = [0]
        switch source {
        case let .commit(_, parent), let .candidate(parent):
            let base: String
            if let parent { base = parent } else {
                base = try await client.run(["hash-object", "-t", "tree", "--stdin"], in: worktree, access: access).line
            }
            if case let .commit(commit, _) = source {
                arguments = ["diff"] + format + [base, commit] + paths
            } else {
                precondition(isTrusted)
                arguments = ["diff", "--cached"] + format + [base] + paths
            }
        case .workingTree:
            precondition(isTrusted)
            switch change.area {
            case .staged: arguments = ["diff", "--cached"] + format + paths
            case .unstaged, .conflicted: arguments = ["diff"] + format + paths
            case .untracked:
                // 与空文件比较时，有差异的退出码是 1。
                arguments = ["diff", "--no-index"] + format.filter { $0 != "--no-relative" } + ["--", "/dev/null", change.path]
                accepts = [0, 1]
            }
        }
        let output = try await client.run(arguments, in: worktree, access: access, literalPaths: true, accepts: accepts, limit: limit)
        let result = GitDiff.parse(output.data, isTruncated: output.isTruncated, rowLimit: limit <= Self.previewLimit ? 12_000 : 120_000)
        try Task.checkCancellation()
        return result
    }

    /// 按差异中的不可变对象读取。路径改名、删除或索引更新后也不改读工作树。
    public func reviewBlob(_ id: String) async throws -> Data? {
        guard GitDiff.objectID(id) != nil else { return nil }
        let result = try await client.run(["cat-file", "blob", id], in: worktree, access: .restricted, limit: (10 << 20) + 1)
        return result.isTruncated ? nil : result.data
    }

    func count(_ arguments: [String]) async throws -> Int {
        Int(try await client.run(["rev-list", "--count"] + arguments, in: worktree, access: access).line) ?? 0
    }

    func config(_ key: String) async throws -> String? {
        let value = try await client.run(["config", "--get", key], in: worktree, access: access, accepts: [0, 1]).line
        return value.isEmpty ? nil : value
    }
}
