import Foundation
import WorkspaceCore

/// 对单个隔离目录执行登录、刷新和登出。每次操作启动并回收一个 app-server。
public struct CodexAccountClient: AccountProvider {
    public let service = AccountService.openAI
    public let directoryName = "codex"

    public typealias Launcher = @Sendable (_ home: URL) throws -> any LineTransport

    private let launch: Launcher
    private let loginTimeout: Duration
    private let requestTimeout: Duration

    public init(launch: @escaping Launcher, loginTimeout: Duration = .seconds(600), requestTimeout: Duration = .seconds(20)) {
        self.launch = launch
        self.loginTimeout = loginTimeout
        self.requestTimeout = requestTimeout
    }

    /// 使用本机安装的官方 Codex CLI。
    public static func system(resolver: ExecutableResolver = ExecutableResolver()) -> CodexAccountClient {
        CodexAccountClient(launch: { home in
            guard let installed = resolver.resolve("codex") else { throw CodexError.clientNotFound }
            let executable = nativeExecutable(for: installed) ?? installed
            return ProcessTransport(process: try ChildProcess(
                executable: executable,
                arguments: ["app-server", "-c", "cli_auth_credentials_store=\"keyring\""],
                environment: environment(home: home, searchPath: resolver.searchPath),
                currentDirectory: home))
        })
    }

    /// npm 安装的 `codex` 是 node 脚本。优先运行包内原生程序，避免依赖 PATH 中某个可能损坏的 node。
    static func nativeExecutable(for installed: URL) -> URL? {
        let script = installed.resolvingSymlinksInPath()
        guard script.pathExtension == "js" else { return nil }
        #if arch(arm64)
        let package = "codex-darwin-arm64", triple = "aarch64-apple-darwin"
        #else
        let package = "codex-darwin-x64", triple = "x86_64-apple-darwin"
        #endif
        let root = script.deletingLastPathComponent().deletingLastPathComponent()
        let packages = [
            root.appendingPathComponent("node_modules/@openai/\(package)"),
            root.deletingLastPathComponent().appendingPathComponent(package),
        ]
        for vendor in packages.map({ $0.appendingPathComponent("vendor/\(triple)") }) {
            for relative in ["bin", "codex"] {
                let directory = vendor.appendingPathComponent(relative).path
                if let native = ExecutableResolver(directories: [directory]).resolve("codex") { return native }
            }
        }
        return nil
    }

    /// 明确列出传入的变量。继承 OPENAI_API_KEY 等会让刷新读到别的账号。
    static func environment(home: URL, searchPath: String) -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        var result = ["CODEX_HOME": home.path, "PATH": searchPath, "HOME": NSHomeDirectory()]
        for key in ["USER", "LOGNAME", "TMPDIR", "LANG", "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY",
                    "https_proxy", "http_proxy", "all_proxy", "no_proxy", "SSL_CERT_FILE"] {
            result[key] = current[key]
        }
        return result
    }

    /// 官方登录。`openURL` 只会收到 OpenAI 域名的 HTTPS 地址。
    public func signIn(home: URL, openURL: @escaping @Sendable (URL) async -> Void) async throws -> AccountReading {
        try await withServer(home: home) { server in
            let login: CodexWire.LoginResponse = try await server.request(
                "account/login/start", ["type": "chatgpt"], timeout: requestTimeout)
            guard let loginID = login.loginId, let url = login.authUrl.flatMap(URL.init(string:)) else {
                throw CodexError.malformedResponse("account/login/start")
            }
            guard Self.isTrustedLoginURL(url) else { throw CodexError.untrustedLoginURL }
            await openURL(url)
            do {
                let result = try await server.waitForLogin(loginID, timeout: loginTimeout)
                guard result.success else { throw CodexError.loginFailed }
            } catch {
                // 取消或超时后释放回调端口，供下一次登录使用。
                await Task { [requestTimeout] in
                    let _: Ignored? = try? await server.request(
                        "account/login/cancel", ["loginId": loginID], timeout: min(requestTimeout, .seconds(3)))
                }.value
                throw error
            }
            return try await read(server, home: home)
        }
    }

    public func refresh(home: URL) async throws -> AccountReading {
        try await withServer(home: home) { try await read($0, home: home) }
    }

    /// 读取用户自己的配置目录。不改动其权限，也不要求凭据存于钥匙串。
    func readExisting(home: URL) async throws -> AccountReading {
        try await withServer(home: home, isOwned: false) { try await query($0) }
    }

    public func signOut(home: URL) async throws {
        try await withServer(home: home) { server in
            let _: Ignored = try await server.request("account/logout", timeout: requestTimeout)
        }
    }

    private func read(_ server: CodexAppServer, home: URL) async throws -> AccountReading {
        // 钥匙串模式下出现该文件说明凭据被降级为明文。
        guard !FileManager.default.fileExists(atPath: home.appendingPathComponent("auth.json").path) else {
            throw CodexError.plaintextCredential
        }
        return try await query(server)
    }

    private func query(_ server: CodexAppServer) async throws -> AccountReading {
        let response: CodexWire.AccountResponse = try await server.request(
            "account/read", ["refreshToken": false], timeout: requestTimeout)
        guard let account = response.account else { throw CodexError.notSignedIn }
        guard account.type == "chatgpt" else { throw CodexError.unsupportedAccount(account.type) }
        let limits: CodexWire.RateLimits = try await server.request("account/rateLimits/read", timeout: requestTimeout)
        guard let userID = response.userId ?? account.email else { throw CodexError.missingIdentity }
        return AccountReading(
            userID: userID,
            workspaceID: limits.accountId ?? response.workspaceRouting?.chatgptAccountId,
            email: account.email,
            workspaceName: account.workspaceName,
            snapshot: limits.snapshot(accountPlan: account.planType, sampledAt: Date()))
    }

    private func withServer<Result: Sendable>(
        home: URL, isOwned: Bool = true, _ body: @Sendable (CodexAppServer) async throws -> Result
    ) async throws -> Result {
        if isOwned { try AppPaths.createPrivateDirectory(home) }
        let server = CodexAppServer(transport: try launch(home))
        do {
            try await server.start(expectedHome: home)
            let result = try await body(server)
            await server.close()
            return result
        } catch {
            await server.close()
            throw error
        }
    }

    public func failure(for error: any Error) -> AccountFailure {
        if let failure = error as? AccountFailure { return failure }
        switch error as? CodexError {
        case .clientNotFound: return .clientNotFound
        case .isolationViolated: return .isolationViolated
        case .plaintextCredential: return .plaintextCredential
        case .notSignedIn: return .signedOut
        case .unsupportedAccount: return .unsupportedAccount
        case .loginFailed: return .loginFailed
        case .loginTimedOut: return .loginTimedOut
        case .untrustedLoginURL: return .untrustedLoginURL
        case .timedOut, .disconnected: return .noResponse
        case let .server(code, message):
            let text = message.lowercased()
            func mentions(_ words: String...) -> Bool { words.contains(where: text.contains) }
            if code == -32601 { return .clientOutdated }
            if mentions("authentication required", "401", "unauthorized", "token_revoked", "sign in again", "refresh token") {
                return .signedOut
            }
            if mentions("429", "too many requests") { return .rateLimited }
            if mentions("403", "forbidden") { return .accessDenied }
            if mentions("error sending request", "dns", "connect", "timed out", "offline") { return .network }
            return .unreadable
        case .malformedResponse, .missingIdentity, nil: return .unreadable
        }
    }

    static func isTrustedLoginURL(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host()?.lowercased(), url.user() == nil else { return false }
        return ["openai.com", "chatgpt.com"].contains { host == $0 || host.hasSuffix(".\($0)") }
    }
}

private struct Ignored: Decodable, Sendable {
    init(from decoder: any Decoder) throws {}
}
