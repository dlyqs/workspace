import Darwin
import Foundation

/// 从 Finder 启动时 PATH 只有系统目录，需要自行查找官方客户端。
/// 只接受当前用户或 root 所有、且其他用户不可改写的文件。
public struct ExecutableResolver: Sendable {
    public var directories: [String]

    public init(home: String = NSHomeDirectory(), inheritedPath: String? = ProcessInfo.processInfo.environment["PATH"]) {
        let known = [
            "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
            "\(home)/.npm-global/bin", "\(home)/.volta/bin", "\(home)/.bun/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        // PATH 中的相对目录会随工作目录变化，不可信。
        let inherited = (inheritedPath ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        var seen = Set<String>()
        directories = (known + inherited).filter { seen.insert($0).inserted }
    }

    public init(directories: [String]) { self.directories = directories }

    public func resolve(_ name: String) -> URL? {
        for directory in directories {
            let path = "\(directory)/\(name)"
            if Self.isTrusted(path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }

    /// 子进程使用的 PATH，保证 `#!/usr/bin/env node` 之类的脚本能找到解释器。
    public var searchPath: String { directories.joined(separator: ":") }

    static func isTrusted(_ path: String) -> Bool {
        guard let real = realpath(path, nil) else { return false }
        defer { free(real) }
        let resolved = String(cString: real)
        var info = stat()
        guard stat(resolved, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              access(resolved, X_OK) == 0, isSafe(info) else { return false }
        var parent = stat()
        guard stat((resolved as NSString).deletingLastPathComponent, &parent) == 0 else { return false }
        return isSafe(parent)
    }

    private static func isSafe(_ info: stat) -> Bool {
        (info.st_uid == 0 || info.st_uid == getuid()) && info.st_mode & S_IWOTH == 0
    }
}
