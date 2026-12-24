import Foundation
import WorkspaceCore

/// Claude Code 的账号与用量输出中本应用用到的部分，对照 2.1.311 和官方 Agent SDK 类型。
enum ClaudeWire {
    struct AuthStatus: Decodable {
        var loggedIn: Bool
        var authMethod: String
        var configDirectory: String?
        var email: String?
        var orgId: String?
        var orgName: String?
        var subscriptionType: String?
    }

    struct Usage: Decodable {
        var subscriptionType: String?
        var rateLimitsAvailable: Bool
        var rateLimits: RateLimits?

        enum CodingKeys: String, CodingKey {
            case subscriptionType = "subscription_type"
            case rateLimitsAvailable = "rate_limits_available"
            case rateLimits = "rate_limits"
        }
    }

    struct Window: Decodable {
        var displayName: String?
        var utilization: Double?
        var preciseUtilization: Double?
        var resetsAt: String?

        enum CodingKeys: String, CodingKey {
            case displayName = "display_name"
            case utilization
            case preciseUtilization = "utilization_precise"
            case resetsAt = "resets_at"
        }
    }

    /// 金额单位为该货币的最小单位。
    struct ExtraUsage: Decodable {
        var isEnabled: Bool?
        var monthlyLimit: Double?
        var usedCredits: Double?
        var utilization: Double?
        var currency: String?

        enum CodingKeys: String, CodingKey {
            case isEnabled = "is_enabled"
            case monthlyLimit = "monthly_limit"
            case usedCredits = "used_credits"
            case utilization, currency
        }
    }

    struct RateLimits: Decodable {
        var fiveHour: Window?
        var sevenDay: Window?
        var sevenDayOAuthApps: Window?
        var sevenDayOpus: Window?
        var sevenDaySonnet: Window?
        var modelScoped: [Window]?
        var extraUsage: ExtraUsage?

        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
            case sevenDayOAuthApps = "seven_day_oauth_apps"
            case sevenDayOpus = "seven_day_opus"
            case sevenDaySonnet = "seven_day_sonnet"
            case modelScoped = "model_scoped"
            case extraUsage = "extra_usage"
        }
    }
}

extension ClaudeWire.RateLimits {
    static let sharedPool = "shared"

    func snapshot(plan: String?, sampledAt: Date) -> QuotaSnapshot {
        var windows: [QuotaWindow] = []
        func add(_ window: ClaudeWire.Window?, pool: String, name: String?, _ period: QuotaWindow.Period) {
            guard let window else { return }
            // 达到上限时精确值可能仍略低于 100，此时以整数值为准。
            let used = window.utilization.map { $0 >= 100 ? $0 : window.preciseUtilization ?? $0 }
            let item = QuotaWindow(poolID: pool, poolName: name, period: period, usedPercent: used,
                                   resetsAt: window.resetsAt.flatMap(Self.date))
            if !windows.contains(where: { $0.id == item.id }) { windows.append(item) }
        }
        add(fiveHour, pool: Self.sharedPool, name: nil, .fiveHours)
        add(sevenDay, pool: Self.sharedPool, name: nil, .week)
        // 新版按模型列出的周额度与旧字段描述同一限制，同名时只保留新版。
        for window in modelScoped ?? [] {
            guard let name = window.displayName, !name.isEmpty else { continue }
            add(window, pool: "model:\(name.lowercased())", name: name, .week)
        }
        add(sevenDayOpus, pool: "model:opus", name: "Opus", .week)
        add(sevenDaySonnet, pool: "model:sonnet", name: "Sonnet", .week)
        add(sevenDayOAuthApps, pool: "oauth-apps", name: "第三方应用", .week)

        let spending = extraUsage.flatMap { extra -> SpendingLimit? in
            guard extra.isEnabled == true else { return nil }
            return SpendingLimit(used: extra.usedCredits.map { Self.money($0, extra.currency) },
                                 limit: extra.monthlyLimit.map { Self.money($0, extra.currency) },
                                 usedPercent: extra.utilization, resetsAt: nil)
        }
        return QuotaSnapshot(plan: plan, windows: windows, sharedPoolID: Self.sharedPool, spending: spending, sampledAt: sampledAt)
    }

    /// 服务返回的小数秒位数不固定，统一去掉后解析。
    static func date(_ text: String) -> Date? {
        let whole = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return try? Date(whole, strategy: .iso8601)
    }

    /// 货币未提供时不猜测单位，只标明为最小单位的数值。
    static func money(_ minorUnits: Double, _ currency: String?) -> String {
        guard let currency, !currency.isEmpty else { return "\(minorUnits.formatted(.number.grouping(.never)))（货币未提供）" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let digits = formatter.maximumFractionDigits
        let amount = minorUnits / pow(10, Double(digits))
        return "\(currency.uppercased()) \(String(format: "%.\(digits)f", amount))"
    }
}
