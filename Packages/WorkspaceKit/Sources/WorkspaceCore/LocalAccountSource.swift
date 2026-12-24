import CryptoKit
import Foundation

/// 本机已登录的官方应用或命令行。原始值会写入账号索引，发布后不可更改。
public enum LocalClient: String, Codable, Sendable, CaseIterable {
    case chatGPT, claudeCode, claudeApp, cursorApp, antigravity

    public var service: AccountService {
        switch self {
        case .chatGPT: .openAI
        case .claudeCode, .claudeApp: .claude
        case .cursorApp: .cursor
        case .antigravity: .gemini
        }
    }

    public var displayName: String {
        switch self {
        // ChatGPT 应用与 Codex CLI 共用 `~/.codex` 中的同一份登录。
        case .chatGPT: "ChatGPT 应用"
        case .claudeCode: "Claude Code"
        case .claudeApp: "Claude 应用"
        case .cursorApp: "Cursor 应用"
        case .antigravity: "Antigravity 应用"
        }
    }
}

/// 不接触密钥即可得到的登录概况，用于发现登录、退出和换号。
public struct LocalLogin: Equatable, Sendable {
    /// 登录身份。同一服务的不同客户端登录同一账号时必须相同。
    public var identity: String
    /// 登录材料的变化标记。续期后会变，用于在失败后及时重试。
    public var revision: String

    public init(identity: String, revision: String) {
        self.identity = identity
        self.revision = revision
    }
}

/// 读取本机官方客户端已有的登录。只读，不续期、不改写、不登出。
public protocol LocalAccountSource: Sendable {
    var client: LocalClient { get }
    /// 当前登录，未登录或未安装时为空。会被频繁调用，不得访问网络、启动进程或触发授权提示。
    func login() -> LocalLogin?
    /// `allowsPrompt` 为 false 时不得弹出钥匙串授权，应改为抛出 `AccountFailure.consentRequired`。
    func read(allowsPrompt: Bool) async throws -> AccountReading
    func failure(for error: any Error) -> AccountFailure
}

public extension LocalAccountSource {
    func failure(for error: any Error) -> AccountFailure { error as? AccountFailure ?? .unreadable }

    /// 登录材料只以摘要参与比较，不保留原文。
    static func revision(of material: String) -> String {
        SHA256.hash(data: Data(material.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
