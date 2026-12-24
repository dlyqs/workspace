import Foundation

/// 一次成功读取。`userID` 与 `email` 只用于计算摘要和脱敏，不落盘。
public struct AccountReading: Sendable {
    public var userID: String
    public var workspaceID: String?
    public var email: String?
    public var workspaceName: String?
    public var snapshot: QuotaSnapshot

    public init(userID: String, workspaceID: String?, email: String?, workspaceName: String? = nil, snapshot: QuotaSnapshot) {
        self.workspaceName = workspaceName
        self.userID = userID
        self.workspaceID = workspaceID
        self.email = email
        self.snapshot = snapshot
    }
}

/// 各服务共用的失败原因。界面据此给出不同提示，刷新策略据此决定是否重试。
public enum AccountFailure: Error, Equatable, Sendable {
    case clientNotFound
    /// 已安装的官方客户端不支持所需查询。
    case clientOutdated
    case isolationViolated
    case plaintextCredential
    case signedOut
    case identityChanged
    case duplicateAccount(UUID)
    /// 登录方式或套餐不提供订阅额度。
    case unsupportedAccount
    case accessDenied
    case rateLimited
    case network
    case noResponse
    case unreadable
    case loginFailed
    case loginTimedOut
    case loginInProgress
    case untrustedLoginURL
    case serviceUnavailable
    /// 读取桌面应用的登录需要用户在钥匙串提示中允许。
    case consentRequired
    /// 桌面应用保存的登录已过期，由该应用自行续期后恢复。
    case waitingForClient
}

/// 单个服务的官方渠道。每次操作只使用传入的独立目录，不保留常驻进程。
public protocol AccountProvider: Sendable {
    var service: AccountService { get }
    /// 账号目录下的配置子目录名，决定钥匙串条目，发布后不可更改。
    var directoryName: String { get }
    func signIn(home: URL, openURL: @escaping @Sendable (URL) async -> Void) async throws -> AccountReading
    func refresh(home: URL) async throws -> AccountReading
    func signOut(home: URL) async throws
    func failure(for error: any Error) -> AccountFailure
}
