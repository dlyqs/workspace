import CryptoKit
import Foundation

/// 可逐个查看的候选索引。没有确认时不改工作树、引用、真实索引或对象库。
public final class GitCommitPreview: Sendable {
    private let directory: URL
    private let candidate: GitRepository
    private let original: GitRepository
    private let signature: SHA256.Digest
    public let included: [GitFileChange]
    public let remaining: [GitFileChange]

    fileprivate init(_ directory: URL, candidate: GitRepository, original: GitRepository,
                     selection: [GitFileChange], status: GitStatus) async throws {
        self.directory = directory
        self.candidate = candidate
        self.original = original
        signature = try await candidate.indexSignature(nil)
        let paths = try await candidate.client.run(["diff", "--cached", "-z", "--no-renames", "--name-only", "--no-relative"],
                                                   in: candidate.worktree, access: .read)
        guard !paths.isTruncated else { throw GitWriteError.changed }
        let actual = Set(paths.fields)
        let selected = Set(selection)
        remaining = status.changes.filter { !selected.contains($0) }
        let grouped = Dictionary(grouping: selection, by: \.path)
        // 同一路径只列一次。选中工作区时从 HEAD 比较到最终版本，仍带上原文件名。
        included = grouped.keys.sorted().compactMap { path in
            guard let group = grouped[path], var item = group.first(where: { $0.area != .staged }) ?? group.first else { return nil }
            if item.kind == .modified, group.contains(where: { $0.area == .staged && $0.kind == .added }) { item.kind = .added }
            if let rename = group.first(where: { $0.kind == .renamed }) {
                item.originalPath = rename.originalPath
                item.kind = .renamed
            }
            return item
        }
        guard !actual.isEmpty else { throw GitWriteError.nothingSelected }
        guard actual == Set(included.flatMap(\.paths)) else { throw GitWriteError.ambiguousSelection }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    public func diff(_ item: GitFileChange, limit: Int = GitRepository.previewLimit) async throws -> GitDiff {
        if included.contains(item) {
            return try await candidate.diff(item, source: .candidate(parent: original.writeCheck?.snapshot.head), limit: limit)
        }
        guard remaining.contains(item) else { throw GitWriteError.changed }
        let diff = try await original.diff(item, source: .workingTree, limit: limit)
        try await original.validateWrite()
        return diff
    }

    /// 仓库的提交钩子可能修改暂存内容。提交已落地时按实际结果提示，不自动推送额外修改。
    public func matchesCommit(_ id: String) async throws -> Bool {
        let result = try await candidate.client.run(["diff", "--cached", "--no-ext-diff", "--quiet", "--ignore-submodules=none", id],
                                                     in: candidate.worktree, access: .read, accepts: [0, 1])
        return result.status == 0
    }

    func validateIndex(_ repository: GitRepository, index: URL?) async throws {
        guard repository.gitDirectory == original.gitDirectory, try await repository.indexSignature(index) == signature else {
            throw GitWriteError.changed
        }
        try await original.validateWrite()
    }
}

extension GitRepository {
    fileprivate func indexSignature(_ index: URL?) async throws -> SHA256.Digest {
        let entries = try await client.run(["ls-files", "--stage", "-z"], in: worktree, access: .read, index: index)
        guard !entries.isTruncated else { throw GitWriteError.changed }
        return SHA256.hash(data: entries.data)
    }

    func composeIndex(_ index: URL, keptPaths: Set<String>, working: [GitFileChange]) async throws {
        try await write(["reset", "-q"], paths: Array(keptPaths), index: index)
        try await write(["add", "-A"], paths: working.flatMap(\.paths), index: index)
    }

    public func previewCommit(_ selection: [GitFileChange]) async throws -> GitCommitPreview {
        guard let check = writeCheck, check.snapshot.operation == nil, check.status.changes(in: .conflicted).isEmpty,
              Set(selection).isSubset(of: check.status.changes) else { throw GitWriteError.changed }
        guard !selection.isEmpty else { throw GitWriteError.nothingSelected }
        let selected = Set(selection)
        let kept = check.status.changes(in: .staged).filter { !selected.contains($0) }
        let keptPaths = Set(kept.flatMap(\.paths))
        let working = selection.filter { $0.area != .staged }
        let mixed = working.flatMap(\.paths).filter(keptPaths.contains)
        guard mixed.isEmpty else { throw GitWriteError.partialSelection(mixed) }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-preview-\(UUID().uuidString)")
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try files.createDirectory(at: root.appendingPathComponent("objects"), withIntermediateDirectories: false)
            let index = root.appendingPathComponent("index")
            let live = gitDirectory.appendingPathComponent("index")
            if files.fileExists(atPath: live.path) { try files.copyItem(at: live, to: index) }
            let isolated = client.previewClient(in: root, objects: commonDirectory.appendingPathComponent("objects"))
            let candidate = GitRepository(client: isolated, worktree: worktree, gitDirectory: gitDirectory,
                                          commonDirectory: commonDirectory, isTrusted: true)
            try await candidate.composeIndex(index, keptPaths: keptPaths, working: working)
            let preview = try await GitCommitPreview(root, candidate: candidate, original: self, selection: selection, status: check.status)
            try await validateWrite()
            return preview
        } catch {
            try? files.removeItem(at: root)
            throw error
        }
    }
}
