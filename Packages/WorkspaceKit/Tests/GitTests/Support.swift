import Foundation
@testable import GitKit
import WorkspaceCore

/// 临时仓库。全局与系统配置均被隔离，不读取用户的 Git 设置。
struct Sandbox: Sendable {
    let root: URL
    let client: GitClient

    init() throws {
        // macOS 的临时目录是符号链接，统一为真实路径。
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("ws-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "[user]\nname = 测试\nemail = t@example.com\n[init]\ndefaultBranch = main\n[commit]\ngpgsign = false\n"
            .write(to: root.appendingPathComponent(".gitconfig"), atomically: true, encoding: .utf8)
        let resolver = ExecutableResolver()
        client = GitClient(executable: resolver.resolve("git")!, searchPath: resolver.searchPath,
                           inherited: ["HOME": root.path, "XDG_CONFIG_HOME": root.path, "TMPDIR": NSTemporaryDirectory()])
    }

    func directory(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func repository(_ name: String = "repo") async throws -> GitRepository {
        let url = try directory(name)
        try await client.run(["init", "-q"], in: url, access: .write)
        return try await GitRepository.open(url, client: client, trusted: true)!
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

func withSandbox(_ body: (Sandbox) async throws -> Void) async throws {
    let sandbox = try Sandbox()
    defer { sandbox.remove() }
    try await body(sandbox)
}

extension GitRepository {
    @discardableResult
    func git(_ arguments: String...) async throws -> String {
        try await client.run(arguments, in: worktree, access: .write).line
    }

    func write(_ path: String, _ text: String) throws {
        let url = worktree.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func read(_ path: String) -> String? { try? String(contentsOf: worktree.appendingPathComponent(path), encoding: .utf8) }

    @discardableResult
    func commitAll(_ message: String) async throws -> String {
        try await git("add", "-A")
        try await git("commit", "-q", "--allow-empty", "-m", message)
        return try await git("rev-parse", "HEAD")
    }
}
