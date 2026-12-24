import Foundation
import WorkspaceCore

/// 终端中 Claude Code 的默认登录。它与 Claude 应用是两份独立的登录，可能属于不同账号。
public struct ClaudeCodeSource: LocalAccountSource {
    public let client = LocalClient.claudeCode
    private let home: URL
    private let reader: ClaudeAccountClient
    private let isInstalled: @Sendable () -> Bool

    /// `home` 是用户主目录。
    init(home: URL, reader: ClaudeAccountClient, isInstalled: @escaping @Sendable () -> Bool = { true }) {
        self.home = home
        self.reader = reader
        self.isInstalled = isInstalled
    }

    public static func system(workDirectory: URL, resolver: ExecutableResolver = ExecutableResolver()) -> ClaudeCodeSource {
        ClaudeCodeSource(home: FileManager.default.homeDirectoryForCurrentUser, reader: ClaudeAccountClient(launch: { arguments, _, directory in
            guard let executable = resolver.resolve("claude") else { throw AccountFailure.clientNotFound }
            return try ChildProcess(executable: executable, arguments: arguments,
                                    environment: ClaudeAccountClient.environment(home: nil, searchPath: resolver.searchPath),
                                    currentDirectory: directory)
        }, workDirectory: workDirectory), isInstalled: { resolver.resolve("claude") != nil })
    }

    private var directory: URL { home.appendingPathComponent(".claude", isDirectory: true) }

    public func login() -> LocalLogin? {
        struct Config: Decodable {
            struct Account: Decodable { var accountUuid: String?; var organizationUuid: String? }
            var oauthAccount: Account?
        }
        guard isInstalled(), let data = try? Data(contentsOf: home.appendingPathComponent(".claude.json")),
              let account = (try? JSONDecoder().decode(Config.self, from: data))?.oauthAccount, let user = account.accountUuid else { return nil }
        // 退出后上面的记录可能仍在，重新登录同一账号时也不变，因此另看凭据的修改时间。
        let file = try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(".credentials.json").path)
        let changed = file?[.modificationDate] as? Date ?? keychainModificationDate(service: "Claude Code-credentials")
        return LocalLogin(identity: ClaudeIdentity.key(account: user, organization: account.organizationUuid),
                          revision: changed.map { String($0.timeIntervalSince1970) } ?? "")
    }

    public func read(allowsPrompt: Bool) async throws -> AccountReading { try await reader.readExisting(home: directory) }
    public func failure(for error: any Error) -> AccountFailure { reader.failure(for: error) }
}

/// 两个客户端登录同一账号时据此只读取一次。
enum ClaudeIdentity {
    static func key(account: String, organization: String?) -> String {
        "\(account.lowercased())/\(organization?.lowercased() ?? "")"
    }

    /// 个人账号的组织名由邮箱生成，不显示也不保存。
    static func teamName(_ name: String?, plan: String?) -> String? {
        let isTeam = ["team", "enterprise"].contains { plan?.lowercased().hasPrefix($0) == true }
        return isTeam && name?.contains("@") == false ? name : nil
    }
}
