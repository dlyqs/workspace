import Foundation
import WorkspaceCore

/// Codex app-server 协议中本应用用到的只读部分，对照 0.170.0 导出的 Schema。
/// 枚举值以字符串保存，服务新增套餐或类型时不会使整次刷新失败。
enum CodexWire {
    struct Initialize: Decodable { var codexHome: String }

    struct Account: Decodable {
        var type: String
        var email: String?
        var planType: String?
        var workspaceName: String?
    }

    struct AccountResponse: Decodable {
        var account: Account?
        var userId: String?
        var workspaceRouting: Routing?
        struct Routing: Decodable { var chatgptAccountId: String? }
    }

    struct LoginResponse: Decodable {
        var type: String
        var authUrl: String?
        var loginId: String?
    }

    struct LoginCompleted: Decodable {
        var loginId: String?
        var success: Bool
        var error: String?
    }

    struct Window: Decodable {
        var usedPercent: Int
        var resetsAt: Int64?
        var windowDurationMins: Int?
    }

    struct Credits: Decodable {
        var hasCredits: Bool
        var unlimited: Bool
        var balance: String?
    }

    struct Pool: Decodable {
        var limitId: String?
        var limitName: String?
        var planType: String?
        var primary: Window?
        var secondary: Window?
        var credits: Credits?
        var individualLimit: SpendLimit?
    }

    /// 工作区为成员设置的消费上限。
    struct SpendLimit: Decodable {
        var limit: String
        var used: String
        var remainingPercent: Int
        var resetsAt: Int64
    }

    struct ResetCredit: Decodable { var status: String; var expiresAt: Int64? }
    struct ResetSummary: Decodable { var availableCount: Int; var credits: [ResetCredit]? }

    struct RateLimits: Decodable {
        var accountId: String?
        var ordinaryUsageAllowed: Bool?
        var rateLimits: Pool
        var rateLimitsByLimitId: [String: Pool]?
        var rateLimitResetCredits: ResetSummary?
    }
}

extension CodexWire.RateLimits {
    func snapshot(accountPlan: String?, sampledAt: Date) -> QuotaSnapshot {
        // 两种视图描述同一批额度，只取一种。
        let pools: [(String, CodexWire.Pool)] = if let byID = rateLimitsByLimitId, !byID.isEmpty {
            byID.sorted { $0.key < $1.key }
        } else {
            [(rateLimits.limitId ?? "default", rateLimits)]
        }
        let windows = pools.flatMap { id, pool in
            [pool.primary, pool.secondary].compactMap { $0 }.map { window in
                QuotaWindow(
                    poolID: id,
                    poolName: pool.limitName,
                    period: Self.period(minutes: window.windowDurationMins),
                    usedPercent: Double(window.usedPercent),
                    resetsAt: window.resetsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) })
            }
        }
        let credits = rateLimits.credits ?? pools.lazy.compactMap { $0.1.credits }.first
        // 兼容视图指向套餐共享池。它没有标识时，仅在唯一一个池的情况下可以确定。
        let shared = rateLimits.limitId ?? (pools.count == 1 ? pools[0].0 : pools.first { $0.0 == "codex" }?.0)
        let spending = rateLimits.individualLimit ?? pools.lazy.compactMap { $0.1.individualLimit }.first
        return QuotaSnapshot(
            plan: rateLimits.planType ?? accountPlan,
            windows: windows,
            sharedPoolID: shared,
            usageAllowed: ordinaryUsageAllowed,
            // 没有点数时服务仍会返回 `0E-10` 这样的零值，不必显示。
            credits: credits.flatMap { credits in
                let isEmpty = credits.balance.flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) } ?? 0 == 0
                return credits.unlimited || credits.hasCredits || !isEmpty
                    ? CreditBalance(balance: credits.balance, unlimited: credits.unlimited) : nil
            },
            resetCredits: rateLimitResetCredits.map { summary in
                ResetCredits(
                    availableCount: summary.availableCount,
                    expirations: (summary.credits ?? [])
                        .filter { $0.status == "available" }
                        .compactMap { $0.expiresAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
                        .sorted())
            },
            spending: spending.map {
                SpendingLimit(used: $0.used, limit: $0.limit, usedPercent: Double(100 - $0.remainingPercent),
                              resetsAt: Date(timeIntervalSince1970: TimeInterval($0.resetsAt)))
            },
            sampledAt: sampledAt)
    }

    /// 周期由服务给出的时长决定。primary 不一定是 5 小时，部分套餐只有周窗口。
    private static func period(minutes: Int?) -> QuotaWindow.Period {
        switch minutes {
        case 300: .fiveHours
        case 10080: .week
        case let value?: .minutes(value)
        case nil: .unknown
        }
    }
}
