import Foundation
import WorkspaceCore

/// 通过官方 Grok Build CLI 登录和读取 Cursor 账号。只调用 `login`、`logout`、`whoami` 和 `usage`，不启动会话。
public struct CursorAccountClient: AccountProvider {
    public typealias Launcher = @Sendable (_ arguments: [String], _ home: URL, _ directory: URL) throws -> ChildProcess

    public let service = AccountService.cursor
    public let directoryName = "cursor"
    private let launch: Launcher
    private let loginTimeout: Duration
    private let requestTimeout: Duration

    public init(launch: @escaping Launcher, loginTimeout: Duration = .seconds(600), requestTimeout: Duration = .seconds(45)) {
        self.launch = launch
        self.loginTimeout = loginTimeout
        self.requestTimeout = requestTimeout
    }

    /// `runtime` 存放客户端解包的约 350 MB 程序文件，由全部账号共用。
    public static func system(runtime: URL, resolver: ExecutableResolver = ExecutableResolver()) -> CursorAccountClient {
        CursorAccountClient(launch: { arguments, home, directory in
            guard let executable = resolver.resolve("grok") else { throw AccountFailure.clientNotFound }
            try AppPaths.createPrivateDirectory(runtime)
            return try ChildProcess(executable: executable, arguments: arguments,
                                    environment: environment(home: home, runtime: runtime, searchPath: resolver.searchPath),
                                    currentDirectory: directory, mergesErrorOutput: true)
        })
    }

    /// 该客户端除 `GROK_HOME` 外还会使用 `~/.grok` 和 `~/.cursor`，因此 `HOME` 也必须隔离。
    static func environment(home: URL, runtime: URL, searchPath: String) -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        var result = [
            "HOME": home.path, "GROK_HOME": grokHome(home).path, "PATH": searchPath,
            "GROK_AGENT_HOST_RUNTIME_DIR": runtime.path, "GROK_DISABLE_AUTOUPDATER": "1",
            // 后台服务随命令退出，不与用户自己的会话共用。
            "GROK_SHARED_DAEMON": "0",
            // 由本应用核对地址后再打开，并固定使用 Cursor 登录页。
            "NO_OPEN_BROWSER": "1", "GROK_SIGN_IN_CHOOSER": "0",
        ]
        for key in ["USER", "LOGNAME", "TMPDIR", "LANG", "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY",
                    "https_proxy", "http_proxy", "all_proxy", "no_proxy", "SSL_CERT_FILE"] {
            result[key] = current[key]
        }
        return result
    }

    static func grokHome(_ home: URL) -> URL { home.appendingPathComponent(".grok", isDirectory: true) }

    public func signIn(home: URL, openURL: @escaping @Sendable (URL) async -> Void) async throws -> AccountReading {
        let status: Int32
        do {
            status = try await run(["login"], home: home, timeout: loginTimeout) { line in
                let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                guard text.hasPrefix("http") else { return }
                guard let url = URL(string: text), Self.isTrustedLoginURL(url) else { throw AccountFailure.untrustedLoginURL }
                await openURL(url)
            }.status
        } catch is DeadlineExceeded { throw AccountFailure.loginTimedOut }
        guard status == 0 else { throw AccountFailure.loginFailed }
        return try await refresh(home: home)
    }

    public func refresh(home: URL) async throws -> AccountReading {
        let identity: CursorWire.Identity = try Self.decode(try await run(["whoami", "--format", "json"], home: home, timeout: requestTimeout).output)
        guard identity.isAuthenticated else { throw AccountFailure.signedOut }
        // 已登录但独立目录中没有登录文件，说明读到了别处的登录。
        guard FileManager.default.fileExists(atPath: Self.grokHome(home).appendingPathComponent("auth.json").path) else {
            throw AccountFailure.isolationViolated
        }
        guard let userID = identity.userInfo?.userId?.text, !userID.isEmpty else { throw AccountFailure.unreadable }

        let result = try await run(["usage", "--json"], home: home, timeout: requestTimeout)
        guard result.status == 0 else { throw Self.usageFailure(String(decoding: result.output, as: UTF8.self)) }
        let usage: CursorWire.Usage = try Self.decode(result.output)
        return AccountReading(userID: userID, workspaceID: nil, email: identity.userInfo?.email,
                              snapshot: try usage.snapshot(sampledAt: Date()))
    }

    public func signOut(home: URL) async throws {
        guard try await run(["logout"], home: home, timeout: requestTimeout).status == 0 else { throw AccountFailure.noResponse }
    }

    public func failure(for error: any Error) -> AccountFailure {
        if let failure = error as? AccountFailure { return failure }
        return error is ChildProcessError || error is DeadlineExceeded ? .noResponse : .unreadable
    }

    static func usageFailure(_ output: String) -> AccountFailure {
        let text = output.lowercased()
        func mentions(_ words: String...) -> Bool { words.contains(where: text.contains) }
        if mentions("not signed in", "session expired", "sign in again") { return .signedOut }
        if mentions("can't report usage yet", "can't show your plan's usage", "unrecognized subcommand", "unexpected argument") { return .clientOutdated }
        if mentions("429", "too many requests", "rate limit") { return .rateLimited }
        if mentions("403", "forbidden") { return .accessDenied }
        if mentions("timed out", "request failed", "network", "connect", "dns") { return .network }
        return .noResponse
    }

    static func isTrustedLoginURL(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host()?.lowercased(), url.user() == nil else { return false }
        return host == "cursor.com" || host.hasSuffix(".cursor.com")
    }

    /// 输出中可能夹有提示行，只取 JSON 对象部分。
    private static func decode<Value: Decodable>(_ output: Data) throws -> Value {
        guard !output.isEmpty else { throw AccountFailure.noResponse }
        let lines = output.split(separator: 0x0A)
        guard let first = lines.firstIndex(where: { $0.first == UInt8(ascii: "{") }),
              let last = lines.lastIndex(where: { $0.last == UInt8(ascii: "}") }), first <= last,
              let value = try? JSONDecoder().decode(Value.self, from: Data(lines[first...last].joined(separator: [0x0A])))
        else { throw AccountFailure.unreadable }
        return value
    }

    private func run(_ arguments: [String], home: URL, timeout: Duration,
                     onLine: @escaping @Sendable (Data) async throws -> Void = { _ in }) async throws -> (status: Int32, output: Data) {
        try AppPaths.createPrivateDirectory(home)
        try AppPaths.createPrivateDirectory(Self.grokHome(home))
        // 在专用空目录运行，避免读到任何项目配置。
        let directory = home.deletingLastPathComponent().appendingPathComponent("work", isDirectory: true)
        try AppPaths.createPrivateDirectory(directory)
        let process = try launch(arguments, home, directory)
        process.closeInput()
        return try await process.collect(within: timeout, onLine: onLine)
    }
}
