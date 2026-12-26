import Foundation
import Observation
import SSHKit

public protocol SSHPasswordStorage: Sendable {
    func password(profile: UUID, target: SSHTarget) throws -> String?
    func save(_ password: String, profile: UUID, target: SSHTarget) throws
    func removeAll(profile: UUID) throws
}

extension PasswordStore: SSHPasswordStorage {}

/// 保存的 VPS 列表。密码只经由钥匙串，不进入配置文件。
@MainActor @Observable
public final class SSHLibrary {
    public private(set) var profiles: [SSHProfile]
    @ObservationIgnored private let store: SSHProfileStore
    @ObservationIgnored private let passwords: any SSHPasswordStorage
    @ObservationIgnored private let command: SSHCommand

    public init(store: SSHProfileStore, passwords: any SSHPasswordStorage, command: SSHCommand = SSHCommand()) {
        self.store = store
        self.passwords = passwords
        self.command = command
        profiles = store.load()
    }

    public func profile(_ id: UUID) -> SSHProfile? { profiles.first { $0.id == id } }

    /// 保存配置。未填写新密码且目标未变时保留旧密码，目标或认证方式变化则要求重新授权。
    public func save(_ profile: SSHProfile, password: String?) async throws {
        try profile.validate()
        let target = try await command.resolve(profile)
        if profile.authentication != .password {
            try passwords.removeAll(profile: profile.id)
        } else if let password, !password.isEmpty {
            try passwords.save(password, profile: profile.id, target: target)
        } else if try passwords.password(profile: profile.id, target: target) == nil {
            try passwords.removeAll(profile: profile.id)
        }
        var updated = profiles
        if let index = updated.firstIndex(where: { $0.id == profile.id }) { updated[index] = profile } else { updated.append(profile) }
        try store.save(updated)
        profiles = updated
    }

    public func delete(_ id: UUID) throws {
        try passwords.removeAll(profile: id)
        let updated = profiles.filter { $0.id != id }
        try store.save(updated)
        profiles = updated
    }
}
