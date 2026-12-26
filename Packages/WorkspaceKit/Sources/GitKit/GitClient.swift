import Foundation
import WorkspaceCore

public struct GitFailure: Error, Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        case notRepository, unsafeOwnership, locked, identityMissing, authentication, hostKey, network, rejected
        case wouldOverwrite, dirty, unmerged, other
    }

    public let command: String
    public let status: Int32
    /// Git 与钩子的原始说明，已去除地址中的凭据。
    public let details: String
    public var reason: Reason { Self.classify(details) }

    static func classify(_ text: String) -> Reason {
        func has(_ parts: String...) -> Bool { parts.contains { text.range(of: $0, options: .caseInsensitive) != nil } }
        if has("not a git repository") { return .notRepository }
        if has("dubious ownership") { return .unsafeOwnership }
        if has(".lock': File exists", "cannot lock ref") { return .locked }
        if has("Please tell me who you are", "unable to auto-detect email", "empty ident name") { return .identityMissing }
        if has("Host key verification failed", "REMOTE HOST IDENTIFICATION HAS CHANGED") { return .hostKey }
        if has("could not read Username", "could not read Password", "Authentication failed", "Permission denied (") { return .authentication }
        if has("Could not resolve host", "Connection refused", "Connection timed out", "Network is unreachable",
               "Operation timed out", "Failed to connect", "Couldn't connect to server") { return .network }
        if has("[rejected]", "[remote rejected]", "\t[rejected") { return .rejected }
        if has("would be overwritten by") { return .wouldOverwrite }
        if has("You have unstaged changes", "Your index contains uncommitted changes") { return .dirty }
        if has("unmerged files", "you need to resolve your current index first", "not possible because you have unmerged") { return .unmerged }
        return .other
    }

    /// 远程地址可能直接写入了令牌。
    static func redact(_ text: String) -> String {
        text.replacingOccurrences(of: "://[^/@\\s]+@", with: "://", options: .regularExpression)
    }
}

public struct GitOutput: Sendable {
    public var status: Int32
    public var data: Data
    public var errors: String
    public var isTruncated: Bool

    /// 去掉末尾唯一的换行。路径本身可能含换行，不能整体修剪。
    public var line: String {
        let text = String(decoding: data, as: UTF8.self)
        return text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    public var fields: [String] { Self.split(data) }

    /// 以 NUL 分隔的字段，保留中间的空字段。
    static func split(_ data: Data) -> [String] {
        var parts = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if parts.last?.isEmpty == true { parts.removeLast() }
        return parts
    }
}

public struct GitClient: Sendable {
    public enum Access: Sendable {
        /// 未受信任的项目：不执行仓库配置中的程序，不访问网络。
        case restricted
        case read
        case write
    }

    public let executable: URL
    private(set) var environment: [String: String]

    public init(executable: URL, searchPath: String, inherited: [String: String] = ProcessInfo.processInfo.environment) {
        self.executable = executable
        // 继承的 GIT_DIR 等变量会把命令指向别的仓库。
        var environment = inherited.filter { !$0.key.hasPrefix("GIT_") }
        environment["PATH"] = searchPath
        // 错误分类依赖英文原文。
        environment["LC_ALL"] = "en_US.UTF-8"
        environment["LANGUAGE"] = "en"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_PAGER"] = "cat"
        environment["GIT_EDITOR"] = "true"
        // 没有可交互的终端。需要密码或核对主机时应立即失败，而不是一直等待。
        environment["SSH_ASKPASS"] = "/usr/bin/false"
        environment["SSH_ASKPASS_REQUIRE"] = "force"
        self.environment = environment
    }

    /// 预览用的索引和新增对象都放在临时目录，真实对象只作为读取来源。
    func previewClient(in directory: URL, objects: URL) -> GitClient {
        var copy = self
        copy.environment["GIT_INDEX_FILE"] = directory.appendingPathComponent("index").path
        copy.environment["GIT_OBJECT_DIRECTORY"] = directory.appendingPathComponent("objects").path
        // Git 以冒号分隔对象目录，双引号内按 C 字符串解释。
        let path = objects.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        copy.environment["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = "\"\(path)\""
        copy.environment["GIT_OPTIONAL_LOCKS"] = "0"
        let options = [("core.hooksPath", "/dev/null"), ("core.splitIndex", "false"), ("core.fsmonitor", "false")]
        copy.environment["GIT_CONFIG_COUNT"] = String(options.count)
        for (i, setting) in options.enumerated() {
            copy.environment["GIT_CONFIG_KEY_\(i)"] = setting.0
            copy.environment["GIT_CONFIG_VALUE_\(i)"] = setting.1
        }
        return copy
    }

    public static func system(resolver: ExecutableResolver = ExecutableResolver()) -> GitClient? {
        resolver.resolve("git").map { GitClient(executable: $0, searchPath: resolver.searchPath) }
    }

    private static let restrictions = [
        "core.fsmonitor=false", "core.hooksPath=/dev/null", "core.sshCommand=/usr/bin/false",
        "log.showSignature=false", "protocol.allow=never", "credential.helper=",
    ].flatMap { ["-c", $0] }

    /// `literalPaths` 只在传入路径时启用。Git 会把它传给钩子，影响钩子自己的路径匹配。
    @discardableResult
    public func run(_ arguments: [String], in directory: URL, access: Access, input: Data? = nil, literalPaths: Bool = false,
                    index: URL? = nil, accepts: Set<Int32> = [0], limit: Int = 64 << 20, timeout: Duration = .seconds(60)) async throws -> GitOutput {
        var environment = environment
        var options = literalPaths ? ["--literal-pathspecs"] : []
        if access != .write { environment["GIT_OPTIONAL_LOCKS"] = "0" }
        if access == .restricted {
            environment["GIT_NO_LAZY_FETCH"] = "1"
            options += Self.restrictions
        }
        if let index { environment["GIT_INDEX_FILE"] = index.path }
        try Task.checkCancellation()
        let process = try ChildProcess(executable: executable, arguments: options + arguments, environment: environment,
                                       currentDirectory: directory, capturesErrorOutput: true, rawOutputLimit: limit)
        if let input {
            Thread.detachNewThread {
                try? process.write(input)
                process.closeInput()
            }
        } else { process.closeInput() }
        let output = try await process.withDeadline(timeout) {
            var data = Data()
            for await chunk in process.lines { data.append(chunk) }
            try Task.checkCancellation()
            // 达到上限时管道已关闭，Git 随后因无法写入而退出。
            return (data, await process.waitForExit(), await process.errorOutput())
        }
        let truncated = output.0.count >= limit
        let errors = GitFailure.redact(String(decoding: output.2, as: UTF8.self)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard accepts.contains(output.1) || truncated else {
            // 部分命令把失败原因写到标准输出。
            let details = errors.isEmpty ? GitFailure.redact(String(decoding: output.0.suffix(8192), as: UTF8.self)) : errors
            throw GitFailure(command: arguments.first { !$0.hasPrefix("-") } ?? "", status: output.1, details: details)
        }
        return GitOutput(status: output.1, data: output.0, errors: errors, isTruncated: truncated)
    }
}
