import CryptoKit
import Foundation

public enum AccountService: String, Codable, Sendable, CaseIterable {
    case openAI, claude, gemini, cursor

    public var displayName: String {
        switch self {
        case .openAI: "ChatGPT"
        case .claude: "Claude"
        // 个人的 Gemini 额度来自 Antigravity，其中也含第三方模型。原始值沿用旧名，已写入索引。
        case .gemini: "Antigravity"
        case .cursor: "Cursor"
        }
    }
}

/// 服务侧身份。只保存带本地盐的摘要和脱敏邮箱，用于发现换号和重复绑定。
public struct AccountIdentity: Codable, Equatable, Sendable {
    public var digest: String
    public var maskedEmail: String?
    /// 团队或企业名称，用于区分同一邮箱下的多个组织。个人账号为空。
    public var workspaceName: String?

    public init(service: AccountService, userID: String, workspaceID: String?, email: String?, workspaceName: String? = nil, salt: String) {
        self.workspaceName = workspaceName
        let material = [salt, service.rawValue, userID, workspaceID ?? ""].joined(separator: "\u{1f}")
        digest = SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
        maskedEmail = email.map(Self.mask)
    }

    static func mask(_ email: String) -> String {
        guard let at = email.lastIndex(of: "@"), at != email.startIndex else { return "•••" }
        return "\(email[email.startIndex])•••\(email[at...])"
    }
}

public struct AccountRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let service: AccountService
    public var identity: AccountIdentity?
    /// 用户起的别名，只用于显示。
    public var alias: String?
    public let createdAt: Date
    /// 在本应用中单独登录过，有自己的独立目录。为 false 时只能在本机客户端登录该账号期间刷新。
    public var ownsLogin: Bool

    public init(id: UUID = UUID(), service: AccountService, identity: AccountIdentity? = nil, alias: String? = nil,
                createdAt: Date = Date(), ownsLogin: Bool = true) {
        self.id = id
        self.service = service
        self.identity = identity
        self.alias = alias
        self.createdAt = createdAt
        self.ownsLogin = ownsLogin
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        service = try container.decode(AccountService.self, forKey: .service)
        identity = try container.decodeIfPresent(AccountIdentity.self, forKey: .identity)
        alias = try container.decodeIfPresent(String.self, forKey: .alias)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        // 旧索引中的账号都是单独登录的。
        ownsLogin = try container.decodeIfPresent(Bool.self, forKey: .ownsLogin) ?? true
    }
}

public struct QuotaWindow: Codable, Equatable, Sendable, Identifiable {
    public enum Period: Codable, Hashable, Sendable {
        case fiveHours, week
        /// 按账期重置的自然月，天数不固定。
        case month
        case minutes(Int)
        case unknown

        /// 数据库与标识使用的稳定文本。
        public var key: String {
            switch self {
            case .fiveHours: "300"
            case .week: "10080"
            case .month: "month"
            case let .minutes(value): String(value)
            case .unknown: "unknown"
            }
        }
    }

    /// 额度池标识。同一池只计一次，不与兼容字段叠加。
    public var poolID: String
    public var poolName: String?
    public var period: Period
    /// 服务未给出时为空，不能当作 0。
    public var usedPercent: Double?
    public var resetsAt: Date?
    public var id: String { "\(poolID)/\(period.key)" }
    public var remainingPercent: Double? { usedPercent.map { min(max(100 - $0, 0), 100) } }

    public init(poolID: String, poolName: String?, period: Period, usedPercent: Double?, resetsAt: Date?) {
        self.poolID = poolID
        self.poolName = poolName
        self.period = period
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }
}

public struct CreditBalance: Codable, Equatable, Sendable {
    public var balance: String?
    public var unlimited: Bool
    public init(balance: String?, unlimited: Bool) { self.balance = balance; self.unlimited = unlimited }
}

/// 重置权益。`expiresAt` 只代表该权益到期，不是订阅或账期日期。
public struct ResetCredits: Codable, Equatable, Sendable {
    public var availableCount: Int
    public var expirations: [Date]
    public init(availableCount: Int, expirations: [Date]) {
        self.availableCount = availableCount
        self.expirations = expirations
    }
}

/// 套餐额度之外的消费上限，例如 Claude 额外用量。金额保留服务口径，不做换算推断。
public struct SpendingLimit: Codable, Equatable, Sendable {
    public var used: String?
    public var limit: String?
    public var usedPercent: Double?
    public var resetsAt: Date?
    public init(used: String?, limit: String?, usedPercent: Double?, resetsAt: Date?) {
        self.used = used
        self.limit = limit
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }
}

public struct QuotaSnapshot: Codable, Equatable, Sendable {
    public var plan: String?
    public var windows: [QuotaWindow]
    /// 套餐共享额度所在的池。独立模型额度不参与账号之间的比较。
    public var sharedPoolID: String?
    /// 服务明确给出的可用状态。为空表示未提供。
    public var usageAllowed: Bool?
    public var credits: CreditBalance?
    public var resetCredits: ResetCredits?
    /// 服务支持可用重置，但这次没有给出。保留服务返回的原因，由界面解释。
    public var resetCreditsUnavailable: String?
    public var spending: SpendingLimit?
    public var sampledAt: Date

    public init(plan: String?, windows: [QuotaWindow], sharedPoolID: String? = nil, usageAllowed: Bool? = nil,
                credits: CreditBalance? = nil, resetCredits: ResetCredits? = nil, spending: SpendingLimit? = nil,
                sampledAt: Date) {
        self.plan = plan
        self.windows = windows
        self.sharedPoolID = sharedPoolID
        self.usageAllowed = usageAllowed
        self.credits = credits
        self.resetCredits = resetCredits
        self.spending = spending
        self.sampledAt = sampledAt
    }

    public var sharedWindows: [QuotaWindow] { windows.filter { $0.poolID == sharedPoolID } }
}
