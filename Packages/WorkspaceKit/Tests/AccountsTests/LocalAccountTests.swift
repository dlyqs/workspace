@testable import AccountsKit
import AppKit
import Foundation
import SwiftUI
import Testing
import WorkspaceCore

private let start = Date(timeIntervalSince1970: 1_798_000_000)

private func reading(_ user: String, used: Double) -> AccountReading {
    AccountReading(userID: user, workspaceID: nil, email: "\(user)@example.com", snapshot: QuotaSnapshot(plan: "plus", windows: [
        QuotaWindow(poolID: "main", poolName: nil, period: .week, usedPercent: used, resetsAt: start + 86400),
    ], sharedPoolID: "main", sampledAt: start))
}

/// 模拟一个本机客户端，可随时登录、退出、换号或失败。
private final class FakeSource: LocalAccountSource, @unchecked Sendable {
    let client: LocalClient
    private let lock = NSLock()
    private var user: String?
    private var revision = 0
    private var failure: AccountFailure?
    private var needsConsent = false
    private var delay: Duration = .zero
    private var prompts: [Bool] = []

    init(_ client: LocalClient, user: String? = nil) { self.client = client; self.user = user }

    var reads: Int { lock.withLock { prompts.count } }
    var promptsAllowed: [Bool] { lock.withLock { prompts } }
    func signIn(_ user: String?) { lock.withLock { self.user = user; revision += 1 } }
    func fail(_ failure: AccountFailure?) { lock.withLock { self.failure = failure } }
    func requireConsent() { lock.withLock { needsConsent = true } }
    func slow(_ delay: Duration) { lock.withLock { self.delay = delay } }

    func login() -> LocalLogin? { lock.withLock { user.map { LocalLogin(identity: "id-\($0)", revision: String(revision)) } } }

    func read(allowsPrompt: Bool) async throws -> AccountReading {
        let (user, failure, delay) = lock.withLock {
            prompts.append(allowsPrompt)
            if allowsPrompt { needsConsent = false }
            return (self.user, needsConsent ? .consentRequired : self.failure, self.delay)
        }
        try await Task.sleep(for: delay)
        if let failure { throw failure }
        guard let user else { throw AccountFailure.signedOut }
        return reading(user, used: 10)
    }
}

/// 单独登录的渠道，用于检查与本机登录的配合。
private struct OwnProvider: AccountProvider {
    let service: AccountService
    let user: String
    var directoryName: String { "own" }
    func signIn(home: URL, openURL: @escaping @Sendable (URL) async -> Void) async throws -> AccountReading {
        try AppPaths.createPrivateDirectory(home)
        return reading(user, used: 50)
    }
    func refresh(home: URL) async throws -> AccountReading { reading(user, used: 60) }
    func signOut(home: URL) async throws {}
    func failure(for error: any Error) -> AccountFailure { error as? AccountFailure ?? .unreadable }
}

private func withStore(_ sources: [FakeSource], providers: [any AccountProvider] = [],
                       _ body: (AccountStore, AppPaths) async throws -> Void) async throws {
    let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("workspace-local-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: paths.root) }
    try await body(AccountStore(paths: paths, providers: providers, sources: sources, now: { start }), paths)
}

@Suite struct LocalDiscovery {
    @Test func switchingAccountsAddsTheNewOneAndKeepsTheOld() async throws {
        let app = FakeSource(.chatGPT, user: "a")
        try await withStore([app]) { store, _ in
            await store.syncChanged()
            #expect(await store.accounts.map(\.record.identity?.maskedEmail) == ["a•••@example.com"])
            #expect(await store.accounts[0].clients == [.chatGPT])
            #expect(await store.accounts[0].status == .ready)

            app.signIn("b")
            await store.syncChanged()
            let accounts = await store.accounts
            #expect(accounts.count == 2)
            #expect(accounts[0].isDormant && accounts[0].snapshot != nil && accounts[1].clients == [.chatGPT])

            // 切回来归入原来的账号，不重复新增。
            app.signIn("a")
            await store.syncChanged()
            #expect(await store.accounts.count == 2)
            #expect(await store.accounts[0].clients == [.chatGPT])
            #expect(await store.accounts[1].isDormant)

            app.signIn(nil)
            await store.syncChanged()
            #expect(await store.accounts.allSatisfy(\.isDormant))
            #expect(await store.localClients[0].needsAttention == false)
        }
    }

    @Test func unchangedLoginIsNotReadAgainEvenAfterRestart() async throws {
        let app = FakeSource(.chatGPT, user: "a")
        try await withStore([app]) { store, paths in
            await store.syncChanged()
            await store.syncChanged()
            #expect(app.reads == 1)
            let restarted = AccountStore(paths: paths, providers: [], sources: [app], now: { start })
            await restarted.syncChanged()
            #expect(app.reads == 1)
            #expect(await restarted.accounts[0].clients == [.chatGPT])
            #expect(await restarted.accounts[0].snapshot?.windows.first?.usedPercent == 10)
            // 令牌续期只改变登录材料，正常状态下不必重读。
            app.signIn("a")
            await restarted.syncChanged()
            #expect(app.reads == 1)
        }
    }

    @Test func sameAccountInTwoClientsIsReadOnce() async throws {
        let code = FakeSource(.claudeCode, user: "a"), app = FakeSource(.claudeApp, user: "a")
        app.requireConsent()
        try await withStore([code, app]) { store, _ in
            await store.syncChanged()
            #expect(code.reads == 1 && app.reads == 0)
            #expect(await store.accounts.count == 1)
            #expect(await store.accounts[0].clients == [.claudeCode, .claudeApp])
        }
    }

    @Test func expiredClientFallsBackToTheOtherWithoutNoise() async throws {
        let code = FakeSource(.claudeCode, user: "a"), app = FakeSource(.claudeApp, user: "a")
        code.fail(.signedOut)
        try await withStore([code, app]) { store, _ in
            await store.syncChanged()
            #expect(await store.accounts[0].clients == [.claudeApp])
            #expect(await store.localClients.allSatisfy { !$0.needsAttention })
            // 在终端重新登录后自动恢复。
            code.fail(nil)
            code.signIn("b")
            await store.syncChanged()
            #expect(await store.accounts.map(\.clients) == [[.claudeApp], [.claudeCode]])
        }
    }

    @Test func promptAppearsOnlyAfterTheUserAllows() async throws {
        let app = FakeSource(.claudeApp, user: "a")
        app.requireConsent()
        try await withStore([app]) { store, _ in
            await store.syncChanged()
            _ = await store.refreshDue()
            await store.refreshAll()
            #expect(app.promptsAllowed.allSatisfy { !$0 })
            #expect(await store.accounts.isEmpty)
            #expect(await store.localClients[0].needsAttention)
            await store.sync(.claude, consenting: .claudeApp)
            #expect(app.promptsAllowed.last == true)
            #expect(await store.accounts[0].clients == [.claudeApp])
            #expect(await store.localClients[0].needsAttention == false)
        }
    }

    @Test func resultReadDuringASwitchIsDiscarded() async throws {
        let app = FakeSource(.chatGPT, user: "a")
        app.slow(.milliseconds(80))
        try await withStore([app]) { store, _ in
            async let sync: Void = store.syncChanged()
            try await Task.sleep(for: .milliseconds(30))
            app.signIn("b")
            await sync
            #expect(await store.accounts.isEmpty)
            await store.syncChanged()
            #expect(await store.accounts.map(\.record.identity?.maskedEmail) == ["b•••@example.com"])
        }
    }

    @Test func removedAccountStaysAwayUntilRestored() async throws {
        let app = FakeSource(.chatGPT, user: "a")
        try await withStore([app]) { store, paths in
            await store.syncChanged()
            try await store.remove(store.accounts[0].id)
            await store.syncChanged()
            await store.refreshAll()
            #expect(await store.accounts.isEmpty)
            #expect(app.reads == 1)
            let restarted = AccountStore(paths: paths, providers: [], sources: [app], now: { start })
            await restarted.syncChanged()
            #expect(await restarted.accounts.isEmpty)
            #expect(await restarted.localClients[0].isIgnored)
            // 移除只针对那个账号，换成别的账号仍会自动加入。
            app.signIn("b")
            await restarted.syncChanged()
            #expect(await restarted.accounts.count == 1)
            app.signIn("a")
            await restarted.syncChanged()
            try await restarted.restoreIgnored()
            #expect(await restarted.accounts.count == 2)
        }
    }

    @Test func ownLoginAndLocalLoginShareOneAccount() async throws {
        let app = FakeSource(.chatGPT)
        try await withStore([app], providers: [OwnProvider(service: .openAI, user: "a")]) { store, paths in
            let id = try await store.add(.openAI) { _ in }
            app.signIn("a")
            await store.syncChanged()
            #expect(await store.accounts.map(\.id) == [id])
            #expect(await store.accounts[0].clients == [.chatGPT])
            #expect(await store.accounts[0].snapshot?.windows[0].usedPercent == 10)
            // 本机登录读不到时改用单独登录。
            app.fail(.network)
            await store.refresh(id)
            #expect(await store.accounts[0].status == .ready)
            #expect(await store.accounts[0].snapshot?.windows[0].usedPercent == 60)
            // 本机换号后仍能刷新。
            app.fail(nil)
            app.signIn("b")
            await store.syncChanged()
            await store.refresh(id)
            #expect(await store.accounts[0].status == .ready)
            #expect(await store.accounts[0].isDormant == false)
            #expect(await store.accounts.count == 2)
        }
    }

    @Test func dormantAccountCanSignInSeparately() async throws {
        let app = FakeSource(.chatGPT, user: "a")
        try await withStore([app], providers: [OwnProvider(service: .openAI, user: "a")]) { store, _ in
            await store.syncChanged()
            let id = await store.accounts[0].id
            app.signIn(nil)
            await store.syncChanged()
            await store.refresh(id)
            #expect(await store.accounts[0].snapshot?.windows[0].usedPercent == 10)
            try await store.reauthorize(id) { _ in }
            await store.refresh(id)
            #expect(await store.accounts[0].record.ownsLogin)
            #expect(await store.accounts[0].snapshot?.windows[0].usedPercent == 60)
        }
    }

    @Test func oldIndexKeepsItsAccountsAsSeparateLogins() throws {
        let json = #"{"id":"1EF8F753-FF3A-427D-ADB4-BD54620B3A85","service":"openAI","createdAt":0,"identity":{"digest":"d"}}"#
        #expect(try JSONDecoder().decode(AccountRecord.self, from: Data(json.utf8)).ownsLogin)
    }
}

@Suite struct LocalText {
    @Test func namesAmountsAndMomentsReadNaturally() throws {
        #expect(AccountText.plan("prolite") == "Pro Lite" && AccountText.plan("max 5x") == "Max 5x")
        #expect(AccountText.plan("unified_pro") == "Unified Pro" && AccountText.plan("Super") == "Super")
        #expect(AccountText.amount("12.50") == "12.5" && AccountText.amount("0E-10") == "0" && AccountText.amount("n/a") == "n/a")
        #expect(AccountText.join("Claude Code", "登录中") == "Claude Code 登录中" && AccountText.join("Claude 应用", "登录中") == "Claude 应用登录中")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        // 2026-12-24 13:26:40，周四。
        let now = Date(timeIntervalSince1970: 1_798_086_400)
        #expect(AccountText.moment(now + 3600, from: now, calendar: calendar) == "今天 14:26")
        #expect(AccountText.moment(now + 86400, from: now, calendar: calendar) == "明天 13:26")
        #expect(AccountText.moment(now + 3 * 86400, from: now, calendar: calendar) == "周日 13:26")
        #expect(AccountText.moment(now + 9 * 86400, from: now, calendar: calendar).contains("1/2"))
    }
}

@MainActor @Suite struct LocalViews {
    /// 趋势弹窗与没有账号时的界面。设置 WORKSPACE_RENDER_DIR 可导出图片检查。
    @Test func trendAndEmptyStateLayOut() async throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("workspace-local-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let model = AccountsModel(store: AccountStore(paths: paths, providers: []), services: [.openAI, .claude, .cursor]) { _ in }
        while model.isDiscovering { try await Task.sleep(for: .milliseconds(5)) }
        try await render(AccountsView(model: model), "empty", CGSize(width: 640, height: 420))
        let row = AccountRowModel(AccountState(record: AccountRecord(service: .openAI), status: .ready, snapshot: reading("a", used: 62).snapshot))
        var failed = row.state
        failed.record.alias = String(repeating: "测试账号", count: 10)
        failed.status = .failed(.network)
        model.apply([failed])
        try await render(AccountsView(model: model), "narrow-failure", CGSize(width: 150, height: 420))
        row.history = [4, 18, 31, 31, 47, 62].enumerated().map { index, used in
            QuotaSample(windowID: "main/10080", sampledAt: start - Double(6 - index) * 21600, usedPercent: used, resetsAt: nil)
        }
        try await render(TrendView(row: row), "trend", CGSize(width: 300, height: 220))
    }

    private func render(_ content: some View, _ name: String, _ size: CGSize) async throws {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let view = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
        view.sizingOptions = []
        window.contentView = view
        try await Task.sleep(for: .milliseconds(150))
        view.layoutSubtreeIfNeeded()
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        #expect(image.pixelsWide > 0)
        if let directory = ProcessInfo.processInfo.environment["WORKSPACE_RENDER_DIR"] {
            try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
    }
}
