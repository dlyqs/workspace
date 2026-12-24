import Foundation
import WorkspaceCore

/// Claude 桌面应用的登录。令牌由该应用加密保存和续期，本应用只在内存中使用，过期后等待它更新。
public struct ClaudeAppSource: LocalAccountSource {
    public let client = LocalClient.claudeApp
    static let host = "https://api.anthropic.com"

    private let configuration: URL
    private let storage: SafeStorage
    private let http: AccountHTTP

    init(configuration: URL, storage: SafeStorage, http: AccountHTTP) {
        self.configuration = configuration
        self.storage = storage
        self.http = http
    }

    public static func system() -> ClaudeAppSource {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ClaudeAppSource(configuration: support.appendingPathComponent("Claude/config.json"),
                               storage: SafeStorage(service: "Claude Safe Storage", accounts: ["Claude Key"], memory: .keychain), http: .system)
    }

    private struct Configuration: Decodable {
        var account: String?
        var organization: String?
        var tokens: String?
        var legacyTokens: String?
        enum CodingKeys: String, CodingKey {
            case account = "lastKnownAccountUuid"
            case organization = "lastActiveOrgUuid"
            case tokens = "oauth:tokenCacheV2"
            case legacyTokens = "oauth:tokenCache"
        }
        /// 退出登录时应用会删除令牌，账号编号则可能保留。
        var caches: [String] { [tokens, legacyTokens].compactMap { $0 } }
    }

    private func load() -> Configuration? {
        (try? Data(contentsOf: configuration)).flatMap { try? JSONDecoder().decode(Configuration.self, from: $0) }
    }

    public func login() -> LocalLogin? {
        guard let configuration = load(), let account = configuration.account, !configuration.caches.isEmpty else { return nil }
        return LocalLogin(identity: ClaudeIdentity.key(account: account, organization: configuration.organization),
                          revision: Self.revision(of: configuration.caches.joined()))
    }

    public func read(allowsPrompt: Bool) async throws -> AccountReading {
        guard let configuration = load(), let account = configuration.account, let organization = configuration.organization,
              !configuration.caches.isEmpty else { throw AccountFailure.signedOut }
        var tokens: [Token] = []
        for cache in configuration.caches {
            guard let encrypted = Data(base64Encoded: cache) else { continue }
            let plain = try await storage.decrypt(encrypted, allowsPrompt: allowsPrompt)
            tokens += try Self.tokens(in: plain, account: account, organization: organization)
        }
        let now = Date()
        guard let token = tokens.filter({ $0.expiresAt > now + 60 }).max(by: { $0.expiresAt < $1.expiresAt }) else {
            throw AccountFailure.waitingForClient
        }
        let headers = ["Authorization": "Bearer \(token.value)", "anthropic-beta": "oauth-2025-04-20"]
        async let profileData = http.json(URL(string: "\(Self.host)/api/oauth/profile")!, headers: headers)
        async let usageData = http.json(URL(string: "\(Self.host)/api/oauth/usage?cedar_ember=1")!, headers: headers)
        let (profile, usage) = try await (profileData, usageData)
        guard let identity = try? JSONDecoder().decode(ClaudeWire.Profile.self, from: profile),
              let report = try? JSONDecoder().decode(ClaudeWire.UsageReport.self, from: usage),
              identity.organization.uuid.lowercased() == organization.lowercased() else { throw AccountFailure.unreadable }
        let snapshot = report.snapshot(plan: identity.organization.plan, sampledAt: Date())
        guard !snapshot.windows.isEmpty else { throw AccountFailure.unsupportedAccount }
        // 与 Claude Code 使用相同的身份口径，两处登录同一账号时会合并。
        return AccountReading(userID: identity.account.email.lowercased(), workspaceID: identity.organization.uuid,
                              email: identity.account.email,
                              workspaceName: ClaudeIdentity.teamName(identity.organization.name, plan: snapshot.plan), snapshot: snapshot)
    }

    struct Token: Equatable { var value: String; var expiresAt: Date }

    /// 键的格式为 `[acct:账号|]客户端:组织:服务地址:权限`。只取当前账号与组织、发往正式服务且可读用量的令牌。
    static func tokens(in plain: Data, account: String, organization: String) throws -> [Token] {
        struct Entry: Decodable { var token: String?; var expiresAt: Double? }
        guard let entries = try? JSONDecoder().decode([String: Entry?].self, from: plain) else { throw AccountFailure.unreadable }
        return entries.compactMap { key, entry in
            var key = key[...]
            if key.hasPrefix("acct:") {
                guard let bar = key.firstIndex(of: "|"),
                      key[..<bar].dropFirst(5).lowercased() == account.lowercased() else { return nil }
                key = key[key.index(after: bar)...]
            }
            let parts = key.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, parts[1].lowercased() == organization.lowercased(), parts[2].hasPrefix("\(host):"),
                  parts[2].dropFirst(host.count + 1).split(separator: " ").contains("user:profile"),
                  let entry, let token = entry.token, !token.isEmpty, let expiry = entry.expiresAt else { return nil }
            return Token(value: token, expiresAt: Date(timeIntervalSince1970: expiry / 1000))
        }
    }
}

// MARK: 接口返回

extension ClaudeWire {
    struct Profile: Decodable {
        struct Account: Decodable { var email: String }
        struct Organization: Decodable {
            var uuid: String
            var name: String?
            var organizationType: String?
            var rateLimitTier: String?
            enum CodingKeys: String, CodingKey {
                case uuid, name
                case organizationType = "organization_type"
                case rateLimitTier = "rate_limit_tier"
            }

            /// `claude_max` 与 `default_claude_max_5x` 合并为 `max 5x`。
            var plan: String? {
                guard let type = organizationType?.replacingOccurrences(of: "claude_", with: "") else { return nil }
                let multiple = rateLimitTier?.split(separator: "_").last.flatMap { $0.hasSuffix("x") && Int($0.dropLast()) != nil ? $0 : nil }
                return [type, multiple.map(String.init)].compactMap { $0 }.joined(separator: " ")
            }
        }
        var account: Account
        var organization: Organization
    }

    /// 与 `get_usage` 同源，另含按模型的周额度和可用重置。可选部分格式变化时只丢弃该部分。
    struct UsageReport: Decodable {
        var limits: RateLimits
        var scoped: [ScopedLimit]
        var resets: ResetInventory?

        enum CodingKeys: String, CodingKey { case limits, resets = "cedar_ember" }

        init(from decoder: any Decoder) throws {
            limits = try RateLimits(from: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            scoped = ((try? container.decodeIfPresent([Lossy<ScopedLimit>].self, forKey: .limits)) ?? [])?.compactMap(\.value) ?? []
            resets = try? container.decodeIfPresent(ResetInventory.self, forKey: .resets)
        }
    }

    struct Lossy<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
    }

    struct ScopedLimit: Decodable {
        struct Scope: Decodable {
            struct Model: Decodable { var display_name: String? }
            var model: Model?
        }
        var kind: String
        var percent: Double?
        var resets_at: String?
        var scope: Scope?
    }

    struct ResetInventory: Decodable {
        struct Grant: Decodable {
            var resets_left: Int
            var starts_at: String?
            var ends_at: String?
            var paused: Bool
        }
        var eligible: Bool
        /// 例如 `no_grant`、`seat`、`cli_version`。
        var ineligible_reason: String?
        var grants: [Lossy<Grant>]?
    }
}

extension ClaudeWire.UsageReport {
    func snapshot(plan: String?, sampledAt: Date) -> QuotaSnapshot {
        var limits = limits
        limits.modelScoped = scoped.filter { $0.kind == "weekly_scoped" }.map {
            ClaudeWire.Window(displayName: $0.scope?.model?.display_name, utilization: $0.percent, preciseUtilization: nil, resetsAt: $0.resets_at)
        }
        var snapshot = limits.snapshot(plan: plan, sampledAt: sampledAt)
        if let resets, resets.eligible {
            let usable = (resets.grants ?? []).compactMap(\.value).filter { grant in
                !grant.paused && (1...50).contains(grant.resets_left)
                    && (grant.starts_at.flatMap(ClaudeWire.RateLimits.date) ?? .distantPast) <= sampledAt
                    && (grant.ends_at.flatMap(ClaudeWire.RateLimits.date) ?? .distantFuture) > sampledAt
            }
            let expirations = usable.flatMap { grant in
                grant.ends_at.flatMap(ClaudeWire.RateLimits.date).map { Array(repeating: $0, count: grant.resets_left) } ?? []
            }
            snapshot.resetCredits = ResetCredits(availableCount: usable.map(\.resets_left).reduce(0, +), expirations: expirations.sorted())
        } else {
            snapshot.resetCreditsUnavailable = resets.map { $0.ineligible_reason ?? "unknown" } ?? "absent"
        }
        return snapshot
    }
}
