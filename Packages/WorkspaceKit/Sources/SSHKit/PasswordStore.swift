import Foundation
import Security

public struct KeychainError: Error, Equatable {
    public var status: OSStatus
}

/// 系统钥匙串中的 SSH 密码。条目名包含配置标识与实际目标，目标变化后旧密码自然取不到。
public struct PasswordStore: Sendable {
    private let service: String
    public init(service: String = "app.workspace.ssh") { self.service = service }

    private func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    static func account(profile: UUID, target: SSHTarget) -> String { "\(profile.uuidString) \(target.description)" }

    public func password(profile: UUID, target: SSHTarget) throws -> String? {
        var query = query(Self.account(profile: profile, target: target))
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    /// 保存后只保留该配置的这一条，避免旧目标的密码残留。
    public func save(_ password: String, profile: UUID, target: SSHTarget) throws {
        try removeAll(profile: profile)
        var attributes = query(Self.account(profile: profile, target: target))
        attributes[kSecValueData] = Data(password.utf8)
        attributes[kSecAttrLabel] = "Workspace SSH \(target.description)"
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func removeAll(profile: UUID) throws {
        let search: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess, let items = result as? [[CFString: Any]] else { throw KeychainError(status: status) }
        for account in items.compactMap({ $0[kSecAttrAccount] as? String }) where account.hasPrefix(profile.uuidString) {
            let status = SecItemDelete(query(account) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
        }
    }
}
