@testable import AccountsKit
import AppKit
import Foundation
import Observation
import SQLite3
import SwiftUI
import Testing
import WorkspaceCore

private let start = Date(timeIntervalSince1970: 1_798_000_000)

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = start
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

private final class FakeProvider: AccountProvider, @unchecked Sendable {
    struct Account { var user: String; var used: Double; var delay: Duration = .zero; var failure: AccountFailure? }
    let service: AccountService
    var directoryName: String { service.rawValue }
    private let lock = NSLock()
    private let clock: Clock
    private var accounts: [String: Account] = [:]
    private var next: Account?
    private var count = 0

    final class Gauge: @unchecked Sendable { let lock = NSLock(); var active = 0, peak = 0 }
    let gauge: Gauge

    init(_ service: AccountService, clock: Clock, gauge: Gauge = Gauge()) { self.service = service; self.clock = clock; self.gauge = gauge }

    var refreshCount: Int { lock.withLock { count } }
    func prepare(_ account: Account) { lock.withLock { next = account } }
    func set(_ home: URL, _ change: (inout Account) -> Void) { lock.withLock { change(&accounts[home.path]!) } }

    func signIn(home: URL, openURL: @escaping @Sendable (URL) async -> Void) async throws -> AccountReading {
        try AppPaths.createPrivateDirectory(home)
        let account = lock.withLock { accounts[home.path] = next!; return next! }
        try await Task.sleep(for: account.delay)
        return reading(account)
    }

    func refresh(home: URL) async throws -> AccountReading {
        let account = lock.withLock { count += 1; return accounts[home.path]! }
        gauge.lock.withLock { gauge.active += 1; gauge.peak = max(gauge.peak, gauge.active) }
        defer { gauge.lock.withLock { gauge.active -= 1 } }
        try await Task.sleep(for: account.delay)
        if let failure = account.failure { throw failure }
        return reading(account)
    }

    func signOut(home: URL) async throws { lock.withLock { accounts[home.path] = nil } }
    func failure(for error: any Error) -> AccountFailure { error as? AccountFailure ?? .unreadable }

    private func reading(_ account: Account) -> AccountReading {
        AccountReading(userID: account.user, workspaceID: nil, email: "\(account.user)@example.com",
                       snapshot: snapshot(used: account.used, at: clock.now))
    }
}

private func snapshot(used: Double?, week: Double? = 20, at date: Date = start, reset: TimeInterval = 3600) -> QuotaSnapshot {
    QuotaSnapshot(plan: "plus", windows: [
        QuotaWindow(poolID: "main", poolName: nil, period: .fiveHours, usedPercent: used, resetsAt: date + reset),
        QuotaWindow(poolID: "main", poolName: nil, period: .week, usedPercent: week, resetsAt: date + 5 * 86400),
        QuotaWindow(poolID: "model", poolName: "独立模型", period: .week, usedPercent: 100, resetsAt: nil),
    ], sharedPoolID: "main", sampledAt: date)
}

private func state(_ snapshot: QuotaSnapshot?, _ status: AccountStatus = .ready, failures: Int = 0) -> AccountState {
    AccountState(record: AccountRecord(service: .openAI), status: status, snapshot: snapshot, lastAttempt: snapshot?.sampledAt,
                 consecutiveFailures: failures)
}

private func withPaths<Result>(isolation: isolated (any Actor)? = #isolation, _ body: (AppPaths) async throws -> Result) async throws -> Result {
    let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("workspace-accounts-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: paths.root) }
    return try await body(paths)
}

@Suite struct StoreBehaviour {
    @Test func fourServicesWithThreeAccountsStaySeparateAcrossRestart() async throws {
        try await withPaths { paths in
            let clock = Clock(), gauge = FakeProvider.Gauge()
            let providers = AccountService.allCases.map { FakeProvider($0, clock: clock, gauge: gauge) }
            let store = AccountStore(paths: paths, providers: providers, now: { clock.now })
            var expected: [UUID: Double] = [:]
            for (row, provider) in providers.enumerated() {
                for column in 0..<3 {
                    // 不同服务使用相同用户名，不得被当作重复账号。
                    provider.prepare(.init(user: "u\(column)", used: 0))
                    let id = try await store.add(provider.service) { _ in }
                    let used = Double(row * 10 + column + 1)
                    expected[id] = used
                    // 先发出的请求后返回，制造乱序。
                    provider.set(store.home(for: id, service: provider.service)) { $0.used = used; $0.delay = .milliseconds(30 - column * 12) }
                }
            }
            clock.advance(60)
            await store.refreshAll()
            func used(_ states: [AccountState]) -> [UUID: Double] {
                Dictionary(uniqueKeysWithValues: states.compactMap { state in state.snapshot?.windows[0].usedPercent.map { (state.id, $0) } })
            }
            #expect(used(await store.accounts) == expected)
            #expect(gauge.peak == 2)
            let restarted = AccountStore(paths: paths, providers: providers, now: { clock.now })
            #expect(used(await restarted.accounts) == expected)
            #expect(await restarted.accounts.allSatisfy { $0.status == .idle })
        }
    }

    @Test func failuresKeepDataAndRateLimitStopsManualRequests() async throws {
        try await withPaths { paths in
            let clock = Clock(), provider = FakeProvider(.openAI, clock: clock)
            let store = AccountStore(paths: paths, providers: [provider], now: { clock.now })
            provider.prepare(.init(user: "a", used: 10))
            let id = try await store.add(.openAI) { _ in }
            let home = store.home(for: id, service: .openAI)
            provider.set(home) { $0.failure = .rateLimited }
            await store.refresh(id)
            #expect(await store.accounts[0].status == .failed(.rateLimited))
            #expect(await store.accounts[0].snapshot?.windows[0].usedPercent == 10)
            await store.refresh(id)
            #expect(provider.refreshCount == 1)
            clock.advance(RefreshPolicy.interval)
            provider.set(home) { $0.failure = nil; $0.used = 40 }
            await store.refresh(id)
            #expect(await store.accounts[0].status == .ready)
            #expect(await store.accounts[0].snapshot?.windows[0].usedPercent == 40)
        }
    }

    @Test func removalDuringRefreshDeletesHistoryAndDirectory() async throws {
        try await withPaths { paths in
            let clock = Clock(), provider = FakeProvider(.claude, clock: clock)
            let store = AccountStore(paths: paths, providers: [provider], now: { clock.now })
            provider.prepare(.init(user: "a", used: 10))
            let id = try await store.add(.claude) { _ in }
            provider.set(store.home(for: id, service: .claude)) { $0.delay = .seconds(30) }
            async let refresh: Void = store.refresh(id)
            try await Task.sleep(for: .milliseconds(30))
            try await store.remove(id)
            await refresh
            #expect(await store.accounts.isEmpty)
            #expect(await store.history(id).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: paths.accountsDirectory.appendingPathComponent(id.uuidString).path))
        }
    }

    @Test func resultStartedBeforeReauthorizationIsDropped() async throws {
        try await withPaths { paths in
            let clock = Clock(), provider = FakeProvider(.openAI, clock: clock)
            let store = AccountStore(paths: paths, providers: [provider], now: { clock.now })
            provider.prepare(.init(user: "a", used: 10))
            let id = try await store.add(.openAI) { _ in }
            provider.set(store.home(for: id, service: .openAI)) { $0.delay = .milliseconds(80); $0.failure = .signedOut }
            async let old: Void = store.refresh(id)
            try await Task.sleep(for: .milliseconds(20))
            provider.prepare(.init(user: "a", used: 55))
            try await store.reauthorize(id) { _ in }
            await old
            #expect(await store.accounts[0].status == .ready)
            #expect(await store.accounts[0].snapshot?.windows[0].usedPercent == 55)
        }
    }

    @Test func reauthorizingAnotherAccountFreezesAndCancellationDoesNot() async throws {
        try await withPaths { paths in
            let clock = Clock(), provider = FakeProvider(.openAI, clock: clock)
            let store = AccountStore(paths: paths, providers: [provider], now: { clock.now })
            provider.prepare(.init(user: "a", used: 10))
            let id = try await store.add(.openAI) { _ in }
            provider.prepare(.init(user: "a", used: 10, delay: .seconds(30)))
            let login = Task { try await store.reauthorize(id) { _ in } }
            try await Task.sleep(for: .milliseconds(30))
            login.cancel()
            await #expect(throws: CancellationError.self) { try await login.value }
            #expect(await store.accounts[0].status == .idle)
            provider.prepare(.init(user: "b", used: 90))
            await #expect(throws: AccountFailure.identityChanged) { try await store.reauthorize(id) { _ in } }
            #expect(await store.accounts[0].status == .identityMismatch)
            #expect(await store.accounts[0].snapshot?.windows[0].usedPercent == 10)
        }
    }

    @Test func aliasSurvivesRestartAndUnknownServiceIsRejected() async throws {
        try await withPaths { paths in
            let clock = Clock(), provider = FakeProvider(.openAI, clock: clock)
            let store = AccountStore(paths: paths, providers: [provider], now: { clock.now })
            provider.prepare(.init(user: "a", used: 10))
            let id = try await store.add(.openAI) { _ in }
            try await store.rename(id, alias: "  工作  ")
            #expect(await AccountStore(paths: paths, providers: [provider]).accounts[0].record.alias == "工作")
            await #expect(throws: AccountFailure.serviceUnavailable) { try await store.add(.gemini) { _ in } }
        }
    }
}

@Suite struct Database {
    @Test func recordsOnlyChangesAndPrunesOldSamples() async throws {
        try await withPaths { paths in
            let database = try SnapshotDatabase(url: paths.accountsDatabase), id = UUID()
            func save(_ used: Double, after: TimeInterval, reset: Date) throws {
                try database.save(QuotaSnapshot(plan: nil, windows: [
                    QuotaWindow(poolID: "p", poolName: nil, period: .week, usedPercent: used, resetsAt: reset),
                ], sharedPoolID: "p", sampledAt: start + after), account: id, digest: "d")
            }
            let reset = start + 86400
            try save(10, after: 0, reset: reset)
            try save(10, after: 60, reset: reset + 5)
            try save(20, after: 120, reset: reset)
            try save(99, after: 30, reset: reset)
            #expect(try database.history(account: id).map(\.usedPercent) == [10, 20])
            #expect(try database.snapshot(account: id, digest: "d")?.windows[0].usedPercent == 20)
            #expect(try database.snapshot(account: id, digest: "other") == nil)
            try save(30, after: SnapshotDatabase.retention + 100, reset: reset)
            #expect(try database.history(account: id).map(\.usedPercent) == [20, 30])
            try database.clearHistory(account: id)
            #expect(try database.history(account: id).isEmpty)
            #expect(try database.snapshot(account: id, digest: "d") != nil)
            let mode = try FileManager.default.attributesOfItem(atPath: paths.accountsDatabase.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
    }

    @Test func damagedFileIsKeptAside() async throws {
        try await withPaths { paths in
            try AppPaths.createPrivateDirectory(paths.root)
            try Data(repeating: 0x41, count: 8192).write(to: paths.accountsDatabase)
            _ = try SnapshotDatabase(url: paths.accountsDatabase)
            #expect(try FileManager.default.contentsOfDirectory(atPath: paths.root.path).contains { $0.contains("damaged") })
        }
    }

    @Test func lockedFileIsNotReplaced() async throws {
        try await withPaths { paths in
            _ = try SnapshotDatabase(url: paths.accountsDatabase)
            var other: OpaquePointer?
            sqlite3_open(paths.accountsDatabase.path, &other)
            defer { sqlite3_close(other) }
            sqlite3_exec(other, "BEGIN EXCLUSIVE", nil, nil, nil)
            #expect(throws: DatabaseError.self) { try SnapshotDatabase(url: paths.accountsDatabase) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: paths.root.path).allSatisfy { !$0.contains("damaged") })
        }
    }
}

@Suite struct PolicyAndOrder {
    @Test func nextCheckFollowsIntervalResetAndBackoff() {
        #expect(RefreshPolicy.nextCheck(for: state(snapshot(used: 1))) == start + RefreshPolicy.interval)
        #expect(RefreshPolicy.nextCheck(for: state(snapshot(used: 1, reset: 120))) == start + 120 + RefreshPolicy.resetGrace)
        // 重置时间已在过去时不得连续请求。
        #expect(RefreshPolicy.nextCheck(for: state(snapshot(used: 1, reset: -120))) == start + RefreshPolicy.interval)
        #expect(RefreshPolicy.nextCheck(for: state(snapshot(used: 1), .failed(.network), failures: 3)) == start + 4 * RefreshPolicy.interval)
        #expect(RefreshPolicy.nextCheck(for: state(snapshot(used: 1), .failed(.network), failures: 30)) == start + RefreshPolicy.maximumBackoff)
        for status in [AccountStatus.signedOut, .identityMismatch, .failed(.accessDenied), .failed(.plaintextCredential)] {
            #expect(RefreshPolicy.nextCheck(for: state(snapshot(used: 1), status)) == nil)
        }
    }

    @Test func staleSummaryUsesLastSuccessfulSample() {
        let now = start + 7200
        var expired = state(snapshot(used: 42), .failed(.network))
        expired.record.alias = "测试账号"
        expired.lastAttempt = now
        #expect(AccountText.displayName(expired) == "测试账号")
        #expect(AccountText.failure(.network, service: .openAI).contains("检查网络"))
        #expect(AccountText.lastSuccess(expired, at: now) == "上次成功更新于" + AccountText.moment(start, from: now))
        expired.snapshot = nil
        #expect(AccountText.lastSuccess(expired, at: now) == "尚未成功读取额度")
    }

    @Test func staleOrExhaustedAccountsAreNotAvailable() {
        #expect(state(snapshot(used: 50)).availability(at: start) == .available)
        #expect(state(snapshot(used: 100)).availability(at: start) == .limited(until: start + 3600))
        // 两个周期都用尽时，以较晚的恢复时间为准。
        #expect(state(snapshot(used: 100, week: 100)).availability(at: start) == .limited(until: start + 5 * 86400))
        #expect(state(snapshot(used: 100)).availability(at: start + 3601) == .unknown)
        #expect(state(snapshot(used: 50)).availability(at: start + 1801) == .unknown)
        #expect(state(snapshot(used: 50), .failed(.network)).availability(at: start) == .unknown)
        #expect(state(snapshot(used: nil, week: nil)).availability(at: start) == .unknown)
    }

    @Test func orderComparesOnlyTheSamePeriod() {
        let a = state(snapshot(used: 80, week: 10, reset: 600)), b = state(snapshot(used: 20, week: 90))
        var weeklyOnly = snapshot(used: 0, week: 5)
        weeklyOnly.windows.removeFirst()
        let c = state(weeklyOnly), stale = state(snapshot(used: 0, week: 0), .failed(.network))
        let all = [stale, a, b, c]
        #expect(AccountOrder.remainingFiveHours.sorted(all, now: start).map(\.id) == [b, a, stale, c].map(\.id))
        #expect(AccountOrder.remainingWeek.sorted(all, now: start).map(\.id) == [c, a, b, stale].map(\.id))
        #expect(AccountOrder.resetFiveHours.sorted(all, now: start).map(\.id) == [a, b, stale, c].map(\.id))
    }

    @Test func timesRespectZoneAndDaylightSaving() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        // 2027-03-14 02:00 起时钟拨快一小时。
        let before = Date(timeIntervalSince1970: 1_805_005_800), after = before + 3600
        #expect(AccountText.time(before, timeZone: zone).contains("01:30"))
        #expect(AccountText.time(after, timeZone: zone).contains("03:30"))
        #expect(AccountText.countdown(to: after, from: before) == "1 小时后")
        #expect(AccountText.countdown(to: before, from: after) == "待复查")
        #expect(AccountText.countdown(to: start + 86400 * 2 + 3600, from: start) == "2 天 1 小时后")
    }

    @Test func percentagesNeverRoundUpToExhausted() {
        let window = QuotaWindow(poolID: "p", poolName: nil, period: .week, usedPercent: 99.6, resetsAt: nil)
        #expect(AccountText.percent(99.6) == "99%" && AccountText.remaining(window) == "1%")
        #expect(AccountText.percent(nil) == "未提供")
    }
}

@MainActor @Suite struct ModelAndView {
    private final class Flag: @unchecked Sendable { var changed = false }

    private func makeModel(_ paths: AppPaths, _ provider: FakeProvider, _ clock: Clock) -> AccountsModel {
        AccountsModel(store: AccountStore(paths: paths, providers: [provider], now: { clock.now }), services: [.openAI, .claude]) { _ in }
    }

    /// 等存储发来的初始空列表先到达，再注入样例。
    private func loaded(_ model: AccountsModel) async throws {
        while model.isDiscovering { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func refreshingOneAccountLeavesOtherRowsUntouched() async throws {
        try await withPaths { paths in
            let clock = Clock(), model = makeModel(paths, FakeProvider(.openAI, clock: clock), clock)
            try await loaded(model)
            var a = state(snapshot(used: 10)), b = state(snapshot(used: 20))
            model.apply([a, b])
            let rows = model.sections[0].rows
            let first = Flag(), second = Flag(), list = Flag()
            withObservationTracking { _ = rows[0].state } onChange: { first.changed = true }
            withObservationTracking { _ = rows[1].state } onChange: { second.changed = true }
            withObservationTracking { _ = model.sections } onChange: { list.changed = true }
            a.status = .refreshing
            model.apply([a, b])
            a.status = .ready
            a.snapshot = snapshot(used: 30)
            model.apply([a, b])
            #expect(first.changed && !second.changed && !list.changed)
            b.status = .signedOut
            model.apply([a, b])
            #expect(second.changed)
        }
    }

    @Test func refreshDoesNotMoveTheSelectedAccountUntilExplicitSort() async throws {
        try await withPaths { paths in
            let clock = Clock(), model = makeModel(paths, FakeProvider(.openAI, clock: clock), clock)
            try await loaded(model)
            let now = Date()
            var a = state(snapshot(used: 12, at: now))
            let b = state(snapshot(used: 51, at: now))
            model.apply([b, a])
            model.setOrder(.remainingFiveHours)
            let first = try #require(model.sections.first?.rows.first)
            #expect(first.id == a.id)
            first.showsTrend = true
            a.status = .refreshing
            model.apply([b, a])
            #expect(!first.showsProgress)
            let deadline = ContinuousClock.now + .seconds(2)
            while !first.showsProgress, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            #expect(first.showsProgress)
            a.status = .ready
            a.snapshot = snapshot(used: 99, at: now)
            model.apply([b, a])
            #expect(!first.showsProgress && model.sections[0].rows[0] === first && first.showsTrend)
            #expect(first.state.snapshot?.sharedWindows.first?.remainingPercent == 1)
            a.status = .failed(.network)
            a.lastAttempt = now + 600
            model.apply([b, a])
            #expect(model.sections[0].rows[0] === first && first.state.snapshot?.sampledAt == now)
            model.setOrder(.remainingFiveHours)
            #expect(model.sections[0].rows[0].id == b.id && model.sections[0].rows[1] === first)
        }
    }

    @Test func scheduleRunsOnlyWhileVisibleAndMergesTriggers() async throws {
        try await withPaths { paths in
            let clock = Clock(), provider = FakeProvider(.openAI, clock: clock), model = makeModel(paths, provider, clock)
            provider.prepare(.init(user: "a", used: 10))
            let id = try await model.store.add(.openAI) { _ in }
            provider.set(model.store.home(for: id, service: .openAI)) { $0.delay = .milliseconds(100) }
            clock.advance(RefreshPolicy.interval)
            #expect(!model.isScheduled && provider.refreshCount == 0)
            let panel = NSObject()
            model.setVisible(true, panel: panel)
            try await Task.sleep(for: .milliseconds(30))
            model.reschedule()
            model.reschedule()
            try await Task.sleep(for: .milliseconds(250))
            #expect(provider.refreshCount == 1)
            #expect(model.isScheduled)
            model.setVisible(false, panel: panel)
            #expect(!model.isScheduled)
        }
    }

    /// 在内存中排版宽窄两种尺寸。设置 WORKSPACE_RENDER_DIR 可导出图片检查。
    @Test(arguments: [900, 380], [NSAppearance.Name.aqua, .darkAqua])
    func overviewLaysOut(width: Int, appearance: NSAppearance.Name) async throws {
        try await withPaths { paths in
            let clock = Clock(), model = makeModel(paths, FakeProvider(.openAI, clock: clock), clock), now = Date()
            try await loaded(model)
            func account(_ service: AccountService, _ alias: String?, _ snapshot: QuotaSnapshot?, _ status: AccountStatus,
                         _ clients: [LocalClient] = [], ownsLogin: Bool = true) -> AccountState {
                AccountState(record: AccountRecord(service: service, identity: AccountIdentity(
                    service: service, userID: alias ?? "x", workspaceID: nil, email: "someone@example.com",
                    workspaceName: alias == "备用" ? "示例团队" : nil, salt: "s"), alias: alias, ownsLogin: ownsLogin),
                    status: status, snapshot: snapshot, lastAttempt: now, clients: clients)
            }
            var weekly = snapshot(used: 0, week: 96, at: now)
            weekly.plan = "prolite"
            weekly.windows = [weekly.windows[1]]
            weekly.resetCredits = ResetCredits(availableCount: 1, expirations: [now + 1.6 * 86400])
            var rich = snapshot(used: 35, at: now, reset: 4800)
            rich.credits = CreditBalance(balance: "12.50", unlimited: false)
            rich.resetCredits = ResetCredits(availableCount: 2, expirations: [now + 86400, now + 9 * 86400])
            var max = snapshot(used: 82, week: 41, at: now)
            max.plan = "max 5x"
            max.windows[2] = QuotaWindow(poolID: "model:opus", poolName: "Opus", period: .week, usedPercent: 63, resetsAt: now + 5 * 86400)
            max.resetCreditsUnavailable = "claude_code"
            max.spending = SpendingLimit(used: "USD 12.34", limit: "USD 50.00", usedPercent: 25, resetsAt: nil)
            var spent = snapshot(used: 100, week: 100, at: now)
            spent.windows.removeLast()
            let gemini = QuotaSnapshot(plan: nil, windows: [("gemini", "Gemini 模型", 38.0, 61.0), ("3p", "Claude 模型", 0, 0)].flatMap { pool, name, short, week in
                [QuotaWindow(poolID: pool, poolName: name, period: .fiveHours, usedPercent: short, resetsAt: short > 0 ? now + 7300 : nil),
                 QuotaWindow(poolID: pool, poolName: name, period: .week, usedPercent: week, resetsAt: week > 0 ? now + 3 * 86400 : nil)]
            }, sharedPoolID: "gemini", sampledAt: now)
            var waiting = LocalClientState(client: .claudeApp, login: LocalLogin(identity: "a", revision: ""), failure: .consentRequired)
            waiting.isReading = false
            model.apply([
                account(.openAI, "工作", rich, .ready), account(.openAI, nil, weekly, .ready, [.chatGPT], ownsLogin: false),
                account(.openAI, "备用", snapshot(used: 60, at: now - 7200), .failed(.network)),
                account(.openAI, "上一个账号", spent, .idle, ownsLogin: false),
                account(.claude, nil, max, .refreshing, [.claudeCode], ownsLogin: false), account(.claude, "旧账号", nil, .signedOut),
                account(.gemini, nil, gemini, .ready, [.antigravity], ownsLogin: false),
            ], clients: [waiting])
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: width > 600 ? 1160 : 2100), styleMask: [.borderless], backing: .buffered, defer: true)
            window.appearance = NSAppearance(named: appearance)
            window.isReleasedWhenClosed = false
            let view = NSHostingView(rootView: AccountsView(model: model).background(Color(nsColor: .windowBackgroundColor)))
            view.sizingOptions = []
            window.contentView = view
            try await Task.sleep(for: .milliseconds(200))
            view.layoutSubtreeIfNeeded()
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            #expect(Int(view.bounds.width) == width && model.sections.count == 3)
            if let directory = ProcessInfo.processInfo.environment["WORKSPACE_RENDER_DIR"] {
                try image.representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: directory).appendingPathComponent("accounts-\(width)-\(appearance == .aqua ? "light" : "dark").png"))
            }
        }
    }
}
