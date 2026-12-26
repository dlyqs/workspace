import CryptoKit
import Foundation

/// 只在准备写入时采样。porcelain 的 M / ? 等状态相同，并不代表工作树内容相同。
struct GitWriteCheck: Sendable {
    let snapshot: GitSnapshot
    let status: GitStatus
    let configuration: SHA256.Digest
    let files: [Stamp]

    struct Stamp: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        let size: off_t
        let seconds: Int
        let nanos: Int

        init(_ path: String) throws {
            var info = stat()
            if lstat(path, &info) != 0 && errno != ENOENT && errno != ENOTDIR { throw GitWriteError.changed }
            device = info.st_dev
            inode = info.st_ino
            mode = info.st_mode
            size = info.st_size
            seconds = info.st_ctimespec.tv_sec
            nanos = info.st_ctimespec.tv_nsec
        }
    }

    static func stamps(_ repository: GitRepository, _ status: GitStatus) throws -> [Stamp] {
        let directory = repository.gitDirectory.path
        var result = try ["index", "HEAD", "MERGE_HEAD", "REBASE_HEAD", "MERGE_MSG", "rebase-merge/git-rebase-todo"]
            .map { try Stamp(directory + "/" + $0) }
        for change in status.changes {
            try Task.checkCancellation()
            for path in change.paths { result.append(try Stamp(repository.worktree.path + "/" + path)) }
        }
        return result
    }
}

extension GitRepository {
    // 仅保存摘要。配置中可能有不能显示或记入日志的远程地址。
    func destinationConfiguration() async throws -> SHA256.Digest {
        let output = try await client.run(["config", "-z", "--get-regexp", "^(remote|branch|push|url)\\."],
                                          in: worktree, access: .read, accepts: [0, 1])
        guard !output.isTruncated else { throw GitWriteError.changed }
        return SHA256.hash(data: output.data)
    }

    /// 返回的副本只供这一次确认使用。进入同仓库串行队列后再次验证，不能复用到下一次写入。
    public func checking(_ snapshot: GitSnapshot, status: GitStatus) async throws -> GitRepository {
        guard isTrusted, !status.isTruncated, status.head == snapshot.head, status.branch == snapshot.branch else {
            throw GitWriteError.changed
        }
        var checked = self
        let files = try GitWriteCheck.stamps(self, status)
        checked.writeCheck = GitWriteCheck(snapshot: snapshot, status: status, configuration: try await destinationConfiguration(), files: files)
        try await checked.validateWrite()
        return checked
    }

    func validateWrite() async throws {
        guard let check = writeCheck else { return }
        async let actual = snapshot()
        async let current = status()
        let configuration = try await destinationConfiguration()
        guard try await actual == check.snapshot, try await current == check.status, configuration == check.configuration,
              try GitWriteCheck.stamps(self, check.status) == check.files else { throw GitWriteError.changed }
    }
}
