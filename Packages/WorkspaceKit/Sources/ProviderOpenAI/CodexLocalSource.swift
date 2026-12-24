import CryptoKit
import Foundation
import WorkspaceCore

/// ChatGPT 应用与 Codex CLI 共用的登录。额度经官方 app-server 读取，令牌由它自行管理。
public struct CodexLocalSource: LocalAccountSource {
    public let client = LocalClient.chatGPT
    private let home: URL
    private let reader: CodexAccountClient

    init(home: URL, reader: CodexAccountClient) {
        self.home = home
        self.reader = reader
    }

    public static func system(resolver: ExecutableResolver = ExecutableResolver()) -> CodexLocalSource {
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        // 没有安装 CLI 时使用 ChatGPT 应用自带的版本。
        let bundled = ExecutableResolver(directories: ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin"])
        return CodexLocalSource(home: home, reader: CodexAccountClient(launch: { home in
            guard let installed = resolver.resolve("codex") ?? bundled.resolve("codex") else { throw CodexError.clientNotFound }
            return ProcessTransport(process: try ChildProcess(
                executable: CodexAccountClient.nativeExecutable(for: installed) ?? installed, arguments: ["app-server"],
                environment: CodexAccountClient.environment(home: home, searchPath: resolver.searchPath), currentDirectory: home))
        }))
    }

    public func login() -> LocalLogin? {
        struct Auth: Decodable {
            struct Tokens: Decodable { var id_token: String?; var account_id: String? }
            var tokens: Tokens?
            var last_refresh: String?
        }
        guard let data = try? Data(contentsOf: home.appendingPathComponent("auth.json")) else { return keychainLogin }
        // 只用 API 密钥时没有订阅额度。
        guard let auth = try? JSONDecoder().decode(Auth.self, from: data), let tokens = auth.tokens else { return nil }
        let user = tokens.id_token.flatMap(TokenClaims.decode)?["sub"] as? String
        guard user != nil || tokens.account_id != nil else { return nil }
        return LocalLogin(identity: "\(user ?? "")/\(tokens.account_id ?? "")", revision: auth.last_refresh ?? "")
    }

    /// 用户把凭据改存钥匙串时没有文件可看，以条目的修改时间代替。续期也会使它变化，只多读一次。
    private var keychainLogin: LocalLogin? {
        guard let real = realpath(home.path, nil) else { return nil }
        defer { free(real) }
        let digest = SHA256.hash(data: Data(String(cString: real).utf8)).map { String(format: "%02x", $0) }.joined()
        return keychainModificationDate(service: "Codex Auth", account: "cli|\(digest.prefix(16))").map {
            LocalLogin(identity: "keychain:\($0.timeIntervalSince1970)", revision: "")
        }
    }

    public func read(allowsPrompt: Bool) async throws -> AccountReading { try await reader.readExisting(home: home) }
    public func failure(for error: any Error) -> AccountFailure { reader.failure(for: error) }
}
