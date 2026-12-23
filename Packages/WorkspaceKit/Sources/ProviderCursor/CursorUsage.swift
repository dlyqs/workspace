import Foundation
import WorkspaceCore

/// Grok Build CLI（原 Cursor）账号与用量命令的输出，对照 2.0.25。
/// 未登录输出已在本机核对。已登录的字段名取自程序内容和 CodexBar 测试样例，待真实账号确认。
enum CursorWire {
    struct Identity: Decodable {
        struct User: Decodable {
            var email: String?
            var userId: UserID?
        }
        var isAuthenticated: Bool
        var userInfo: User?
    }

    /// 不同版本可能返回数字或文本。
    struct UserID: Decodable {
        var text: String
        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            text = if let number = try? container.decode(Int64.self) { String(number) } else { try container.decode(String.self) }
        }
    }

    struct Usage: Decodable {
        struct PayAsYouGo: Decodable {
            var mode: String?
            var usedCents: Double?
            var limitCents: Double?
        }
        var status: String
        var plan: String?
        var period: String?
        var usedPercent: Double?
        var resetsAt: String?
        var payAsYouGo: PayAsYouGo?
        var hasPartialFailure: Bool

        enum CodingKeys: String, CodingKey { case status, plan, period, usedPercent, resetsAt, payAsYouGo, partialFailure }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            status = try container.decode(String.self, forKey: .status)
            plan = try container.decodeIfPresent(String.self, forKey: .plan)
            period = try container.decodeIfPresent(String.self, forKey: .period)
            usedPercent = try container.decodeIfPresent(Double.self, forKey: .usedPercent)
            resetsAt = try container.decodeIfPresent(String.self, forKey: .resetsAt)
            payAsYouGo = try container.decodeIfPresent(PayAsYouGo.self, forKey: .payAsYouGo)
            // 内容形式未公开，只判断是否为空。
            hasPartialFailure = try container.contains(.partialFailure) && !container.decodeNil(forKey: .partialFailure)
        }
    }
}

extension CursorWire.Usage {
    static let sharedPool = "included"

    func snapshot(sampledAt: Date) throws -> QuotaSnapshot {
        switch status {
        case "ok": break
        // 团队代管、API 密钥或自带端点，没有个人套餐额度。
        case "managedByTeam", "selfMetered", "apiKey", "modelEndpoint", "noBillingData": throw AccountFailure.unsupportedAccount
        default: throw AccountFailure.unreadable
        }
        guard !hasPartialFailure else { throw AccountFailure.network }
        guard let usedPercent, usedPercent.isFinite, usedPercent >= 0 else { throw AccountFailure.unreadable }
        let period: QuotaWindow.Period = switch period {
        case "weekly": .week
        case "monthly": .month
        default: .unknown
        }
        let window = QuotaWindow(poolID: Self.sharedPool, poolName: nil, period: period, usedPercent: usedPercent,
                                 resetsAt: resetsAt.flatMap(Self.date))
        return QuotaSnapshot(plan: plan, windows: [window], sharedPoolID: Self.sharedPool,
                             spending: payAsYouGo.flatMap(Self.spending), sampledAt: sampledAt)
    }

    private static func spending(_ value: CursorWire.Usage.PayAsYouGo) -> SpendingLimit? {
        let limit: String? = switch value.mode {
        case "unlimited": "不限"
        case "noPersonalLimit": "未设个人上限"
        default: value.limitCents.map(dollars)
        }
        guard value.usedCents != nil || limit != nil else { return nil }
        let percent: Double? = if let used = value.usedCents, let limit = value.limitCents, limit > 0 { used / limit * 100 } else { nil }
        return SpendingLimit(used: value.usedCents.map(dollars), limit: limit, usedPercent: percent, resetsAt: nil)
    }

    private static func dollars(_ cents: Double) -> String { String(format: "USD %.2f", cents / 100) }

    private static func date(_ text: String) -> Date? {
        let whole = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return try? Date(whole, strategy: .iso8601)
    }
}
