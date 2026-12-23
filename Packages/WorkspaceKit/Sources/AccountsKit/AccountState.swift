import Foundation
import WorkspaceCore

public enum AccountStatus: Equatable, Sendable {
    case idle
    case signingIn
    case refreshing
    case ready
    /// 登录失效或未登录，需要重新授权。
    case signedOut
    /// 目录中的登录已换成别的账号，停止写入直到用户处理。
    case identityMismatch
    case failed(AccountFailure)

    init(_ failure: AccountFailure) {
        self = switch failure {
        case .signedOut: .signedOut
        case .identityChanged: .identityMismatch
        default: .failed(failure)
        }
    }

    public var isBusy: Bool { self == .signingIn || self == .refreshing }
}

public struct AccountState: Equatable, Sendable, Identifiable {
    public var record: AccountRecord
    public var status: AccountStatus
    /// 最近一次成功的数据。失败时保留，由界面标出原时间。
    public var snapshot: QuotaSnapshot?
    /// 最近一次尝试的时间，含失败。
    public var lastAttempt: Date?
    public var consecutiveFailures = 0
    public var id: UUID { record.id }

    public init(record: AccountRecord, status: AccountStatus = .idle, snapshot: QuotaSnapshot? = nil,
                lastAttempt: Date? = nil, consecutiveFailures: Int = 0) {
        self.record = record
        self.status = status
        self.snapshot = snapshot
        self.lastAttempt = lastAttempt
        self.consecutiveFailures = consecutiveFailures
    }
}

public enum Availability: Equatable, Sendable {
    case available
    /// 共享额度用尽。时间为全部用尽周期都恢复的时刻，未提供则为空。
    case limited(until: Date?)
    /// 数据缺失、过期或当前无法刷新，不能据此推荐。
    case unknown
}

public extension AccountState {
    /// 超过两个刷新周期，或采样后已有周期重置，旧数值不再代表现状。
    func isStale(at now: Date) -> Bool {
        guard let snapshot else { return true }
        if now.timeIntervalSince(snapshot.sampledAt) > RefreshPolicy.interval * 2 { return true }
        return snapshot.windows.contains { window in
            window.resetsAt.map { $0 > snapshot.sampledAt && $0 <= now } ?? false
        }
    }

    func availability(at now: Date) -> Availability {
        guard let snapshot, !isStale(at: now), status == .ready || status == .refreshing else { return .unknown }
        let exhausted = snapshot.sharedWindows.filter { ($0.usedPercent ?? 0) >= 100 }
        if !exhausted.isEmpty || snapshot.usageAllowed == false {
            let resets = exhausted.map(\.resetsAt)
            return .limited(until: resets.contains(nil) ? nil : resets.compactMap { $0 }.max())
        }
        guard snapshot.sharedWindows.contains(where: { $0.usedPercent != nil }) else { return .unknown }
        return .available
    }
}

/// 账号排序。剩余量只在同一周期之间比较，5 小时与每周额度不能互相换算。
public enum AccountOrder: Hashable, Sendable, CaseIterable {
    case added
    case remainingFiveHours, remainingWeek, remainingMonth
    case resetFiveHours, resetWeek, resetMonth

    /// 过期或缺少该周期的账号排在最后，并保持添加顺序。
    public func sorted(_ accounts: [AccountState], now: Date) -> [AccountState] {
        func ranked(_ period: QuotaWindow.Period, _ key: (QuotaWindow) -> Double?) -> [AccountState] {
            accounts.enumerated().map { index, account -> (key: Double, index: Int, account: AccountState) in
                let usable = account.availability(at: now) != .unknown
                let window = usable ? account.snapshot?.sharedWindows.first { $0.period == period } : nil
                return (window.flatMap(key) ?? .infinity, index, account)
            }
            .sorted { ($0.key, $0.index) < ($1.key, $1.index) }
            .map(\.account)
        }
        switch self {
        case .added: return accounts
        case .remainingFiveHours: return ranked(.fiveHours) { $0.usedPercent }
        case .remainingWeek: return ranked(.week) { $0.usedPercent }
        case .remainingMonth: return ranked(.month) { $0.usedPercent }
        case .resetFiveHours: return ranked(.fiveHours) { $0.resetsAt?.timeIntervalSince1970 }
        case .resetWeek: return ranked(.week) { $0.resetsAt?.timeIntervalSince1970 }
        case .resetMonth: return ranked(.month) { $0.resetsAt?.timeIntervalSince1970 }
        }
    }
}

/// 自动刷新的时机。只在账号界面可见时使用。
public enum RefreshPolicy {
    public static let interval: TimeInterval = 15 * 60
    static let maximumBackoff: TimeInterval = 4 * 3600
    /// 重置后稍等再查，避免服务端尚未更新。
    static let resetGrace: TimeInterval = 30

    /// 下次自动检查的时间。返回空表示需要用户处理，不再自动重试。
    public static func nextCheck(for state: AccountState) -> Date? {
        switch state.status {
        case .signingIn, .refreshing, .signedOut, .identityMismatch: return nil
        case let .failed(failure):
            guard isTransient(failure) else { return nil }
            let delay = min(interval * pow(2, Double(max(state.consecutiveFailures - 1, 0))), maximumBackoff)
            return (state.lastAttempt ?? .distantPast) + delay
        case .idle, .ready:
            // 重启后以已存快照的时间为准，刚刷新过的账号不重复请求。
            guard let last = state.lastAttempt ?? state.snapshot?.sampledAt else { return .distantPast }
            let resets = (state.snapshot?.windows ?? []).compactMap { $0.resetsAt.map { $0 + resetGrace } }
            return ([last + interval] + resets.filter { $0 > last }).min()
        }
    }

    /// 服务限流期间，手动刷新也不发送请求。
    public static func blockedUntil(_ state: AccountState) -> Date? {
        state.status == .failed(.rateLimited) ? nextCheck(for: state) : nil
    }

    private static func isTransient(_ failure: AccountFailure) -> Bool {
        switch failure {
        case .network, .noResponse, .unreadable, .rateLimited: true
        default: false
        }
    }
}
