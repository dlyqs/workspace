import Foundation
import WorkspaceCore

/// 对单个隔离目录执行登录、刷新和登出。只调用官方 Claude Code 的账号命令和 `get_usage` 控制请求，
/// 从不发送用户消息，因此不会产生模型请求。
public struct ClaudeAccountClient: AccountProvider {
    public typealias Launcher = @Sendable (_ arguments: [String], _ home: URL, _ directory: URL) throws -> ChildProcess

    public let service = AccountService.claude
    public let directoryName = "claude"
    private let launch: Launcher
    /// 运行命令的空目录。为空时使用账号目录旁的 `work`。
    private let workDirectory: URL?
    private let loginTimeout: Duration
    private let requestTimeout: Duration

    public init(launch: @escaping Launcher, workDirectory: URL? = nil, loginTimeout: Duration = .seconds(600),
                requestTimeout: Duration = .seconds(30)) {
        self.launch = launch
        self.workDirectory = workDirectory
        self.loginTimeout = loginTimeout
        self.requestTimeout = requestTimeout
    }

    /// 使用本机安装的官方 Claude Code。
    public static func system(resolver: ExecutableResolver = ExecutableResolver()) -> ClaudeAccountClient {
        ClaudeAccountClient(launch: { arguments, home, directory in
            guard let executable = resolver.resolve("claude") else { throw AccountFailure.clientNotFound }
            return try ChildProcess(executable: executable, arguments: arguments,
                                    environment: environment(home: home, searchPath: resolver.searchPath),
                                    currentDirectory: directory)
        })
    }

    /// 明确列出传入的变量。继承 ANTHROPIC_API_KEY 或 CLAUDE_CODE_OAUTH_TOKEN 会读到别的账号。
    /// `home` 为空时使用默认登录。此时不能传 CLAUDE_CONFIG_DIR，即使值相同也会指向另一个钥匙串条目。
    static func environment(home: URL?, searchPath: String) -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        var result = ["PATH": searchPath, "HOME": NSHomeDirectory(), "DISABLE_AUTOUPDATER": "1"]
        result["CLAUDE_CONFIG_DIR"] = home?.path
        for key in ["USER", "LOGNAME", "TMPDIR", "LANG", "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY",
                    "https_proxy", "http_proxy", "all_proxy", "no_proxy", "SSL_CERT_FILE", "NODE_EXTRA_CA_CERTS"] {
            result[key] = current[key]
        }
        return result
    }

    /// 官方客户端自行打开默认浏览器并在本机接收回调，本应用不接触登录地址和授权码。
    public func signIn(home: URL, openURL: @escaping @Sendable (URL) async -> Void) async throws -> AccountReading {
        // 登录前先核对目录，避免把登录写到默认配置中。
        _ = try await status(home: home)
        do {
            let login = try await run(["auth", "login", "--claudeai"], home: home, timeout: loginTimeout, keepsInputOpen: true)
            guard login.status == 0 else { throw AccountFailure.loginFailed }
        } catch is DeadlineExceeded { throw AccountFailure.loginTimedOut }
        return try await refresh(home: home)
    }

    public func refresh(home: URL) async throws -> AccountReading {
        try await read(try await status(home: home), home: home)
    }

    /// 读取用户自己的 Claude Code 登录。凭据由该客户端自行保存和续期，本应用不接触。
    func readExisting(home: URL) async throws -> AccountReading {
        try await read(try await status(home: home, isOwned: false), home: home)
    }

    private func read(_ status: ClaudeWire.AuthStatus, home: URL) async throws -> AccountReading {
        guard status.loggedIn else { throw AccountFailure.signedOut }
        guard status.authMethod == "claude.ai" else { throw AccountFailure.unsupportedAccount }
        guard let email = status.email?.lowercased(), !email.isEmpty else { throw AccountFailure.unreadable }
        let usage = try await usage(home: home)
        guard usage.rateLimitsAvailable else { throw AccountFailure.unsupportedAccount }
        // 套餐适用额度但本次没有取到，不能当作用量为 0。
        guard let limits = usage.rateLimits else { throw AccountFailure.network }
        var snapshot = limits.snapshot(plan: usage.subscriptionType ?? status.subscriptionType, sampledAt: Date())
        guard !snapshot.windows.isEmpty else { throw AccountFailure.unreadable }
        // 官方命令只在交互界面中查询可用重置，`get_usage` 里始终为空，不能当作没有。
        snapshot.resetCreditsUnavailable = "claude_code"
        return AccountReading(userID: email, workspaceID: status.orgId, email: status.email,
                              workspaceName: ClaudeIdentity.teamName(status.orgName, plan: snapshot.plan), snapshot: snapshot)
    }

    public func signOut(home: URL) async throws {
        guard try await run(["auth", "logout"], home: home, timeout: requestTimeout).status == 0 else {
            throw AccountFailure.noResponse
        }
    }

    public func failure(for error: any Error) -> AccountFailure {
        if let failure = error as? AccountFailure { return failure }
        return error is ChildProcessError || error is DeadlineExceeded ? .noResponse : .unreadable
    }

    // MARK: 查询

    private func status(home: URL, isOwned: Bool = true) async throws -> ClaudeWire.AuthStatus {
        // 未登录时退出码为 1，但输出仍然完整。
        let output = try await run(["auth", "status", "--json"], home: home, timeout: requestTimeout).output
        guard let status = try? JSONDecoder().decode(ClaudeWire.AuthStatus.self, from: output) else {
            throw output.isEmpty ? AccountFailure.noResponse : .clientOutdated
        }
        guard let directory = status.configDirectory else { throw AccountFailure.clientOutdated }
        guard Self.canonical(directory) == Self.canonical(home.path) else { throw AccountFailure.isolationViolated }
        // 钥匙串不可用时官方客户端会改写明文文件。
        guard !isOwned || !FileManager.default.fileExists(atPath: home.appendingPathComponent(".credentials.json").path) else {
            throw AccountFailure.plaintextCredential
        }
        return status
    }

    func usage(home: URL) async throws -> ClaudeWire.Usage {
        let process = try launch([
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--strict-mcp-config", "--no-session-persistence", "--settings", #"{"disableAllHooks":true}"#,
        ], home, try prepareWorkDirectory(home))
        return try await process.withDeadline(requestTimeout) {
            try process.write(Data(#"{"type":"control_request","request_id":"init","request":{"subtype":"initialize"}}"#.utf8) + [0x0A])
            for await line in process.lines {
                guard let reply = Self.reply(line) else { continue }
                if let error = reply.error {
                    throw error.contains("Unsupported control request") ? AccountFailure.clientOutdated : .unreadable
                }
                if reply.id == "init" {
                    // 跳过对本机会话记录的扫描，只取套餐额度。
                    try process.write(Data(
                        #"{"type":"control_request","request_id":"usage","request":{"subtype":"get_usage","skip_behaviors":true}}"#.utf8) + [0x0A])
                } else if reply.id == "usage" {
                    guard let usage = try? JSONDecoder().decode(ClaudeWire.Usage.self, from: reply.body) else {
                        throw AccountFailure.unreadable
                    }
                    return usage
                }
            }
            throw AccountFailure.noResponse
        }
    }

    private static func reply(_ line: Data) -> (id: String, body: Data, error: String?)? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              object["type"] as? String == "control_response", let response = object["response"] as? [String: Any],
              let id = response["request_id"] as? String else { return nil }
        if response["subtype"] as? String == "error" { return (id, Data(), response["error"] as? String ?? "") }
        let body = try? JSONSerialization.data(withJSONObject: response["response"] ?? [String: Any](), options: .fragmentsAllowed)
        return (id, body ?? Data(), nil)
    }

    // MARK: 进程

    private func run(_ arguments: [String], home: URL, timeout: Duration, keepsInputOpen: Bool = false) async throws
        -> (status: Int32, output: Data) {
        let process = try launch(arguments, home, try prepareWorkDirectory(home))
        if !keepsInputOpen { process.closeInput() }
        return try await process.collect(within: timeout)
    }

    /// 在账号目录下的专用空目录运行，避免读到任何项目配置。
    private func prepareWorkDirectory(_ home: URL) throws -> URL {
        if let workDirectory {
            try AppPaths.createPrivateDirectory(workDirectory)
            return workDirectory
        }
        try AppPaths.createPrivateDirectory(home)
        let directory = home.deletingLastPathComponent().appendingPathComponent("work", isDirectory: true)
        try AppPaths.createPrivateDirectory(directory)
        return directory
    }

    private static func canonical(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }
}
