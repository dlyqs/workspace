import AccountsKit
import Foundation
@testable import ProviderOpenAI
import Testing
import WorkspaceCore

private func parse(_ json: String) throws -> QuotaSnapshot {
    try JSONDecoder().decode(CodexWire.RateLimits.self, from: Data(json.utf8))
        .snapshot(accountPlan: "plus", sampledAt: Date(timeIntervalSince1970: 0))
}

private let alice = FakeCodex.Profile(userID: "user-a", email: "alice@example.com", limits: FakeCodex.limits(10))
private let bob = FakeCodex.Profile(userID: "user-b", email: "bob@example.com", limits: FakeCodex.limits(70))

@Suite struct RateLimitParsing {
    @Test func sharedPoolIsCountedOnceWhenBothViewsArePresent() throws {
        let snapshot = try parse("""
        {"rateLimits":{"limitId":"codex","primary":{"usedPercent":20,"windowDurationMins":300}},
         "rateLimitsByLimitId":{
           "codex":{"limitId":"codex","primary":{"usedPercent":20,"windowDurationMins":300,"resetsAt":1798000000},
                    "secondary":{"usedPercent":55,"windowDurationMins":10080}},
           "spark":{"limitId":"spark","limitName":"Spark","primary":{"usedPercent":3,"windowDurationMins":300}}}}
        """)
        #expect(snapshot.windows.map(\.id).count == 3)
        #expect(snapshot.windows.filter { $0.poolID == "codex" }.map(\.period) == [.fiveHours, .week])
        #expect(snapshot.windows.first?.resetsAt == Date(timeIntervalSince1970: 1_798_000_000))
        #expect(snapshot.windows.last?.poolName == "Spark")
    }

    @Test func spendingLimitAndServerPermissionAreKept() throws {
        let snapshot = try parse("""
        {"ordinaryUsageAllowed":false,"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":10080},
          "individualLimit":{"limit":"50.00","used":"12.50","remainingPercent":75,"resetsAt":1799000000}}}
        """)
        #expect(snapshot.usageAllowed == false)
        #expect(snapshot.sharedPoolID == "codex")
        #expect(snapshot.spending == SpendingLimit(used: "12.50", limit: "50.00", usedPercent: 25,
                                                   resetsAt: Date(timeIntervalSince1970: 1_799_000_000)))
    }

    @Test(arguments: [
        ("codex account authentication required to read rate limits", AccountFailure.signedOut),
        ("status 429 Too Many Requests", .rateLimited), ("status 403 Forbidden", .accessDenied),
        ("error sending request for url", .network), ("something else", .unreadable),
    ])
    func serverErrorsAreDistinguished(message: String, expected: AccountFailure) {
        #expect(CodexAccountClient.system().failure(for: CodexError.server(code: -32603, message: message)) == expected)
    }

    @Test func weeklyOnlyPrimaryIsNotTreatedAsFiveHours() throws {
        let snapshot = try parse(#"{"rateLimits":{"primary":{"usedPercent":40,"windowDurationMins":10080}}}"#)
        #expect(snapshot.windows.map(\.period) == [.week])
    }

    @Test func missingFieldsStayMissing() throws {
        let snapshot = try parse(#"{"rateLimits":{"primary":{"usedPercent":1}},"rateLimitsByLimitId":null}"#)
        #expect(snapshot.windows.map(\.period) == [.unknown])
        #expect(snapshot.windows[0].resetsAt == nil)
        #expect(snapshot.credits == nil)
        #expect(snapshot.resetCredits == nil)
        #expect(snapshot.plan == "plus")
    }

    @Test func unknownPlanAndResetCreditStatesDoNotFail() throws {
        let snapshot = try parse("""
        {"rateLimits":{"planType":"future_plan","credits":{"hasCredits":true,"unlimited":false,"balance":"12.50"}},
         "rateLimitResetCredits":{"availableCount":1,"credits":[
           {"id":"1","status":"available","resetType":"codexRateLimits","grantedAt":1,"expiresAt":1799000000},
           {"id":"2","status":"redeemed","resetType":"codexRateLimits","grantedAt":1,"expiresAt":1700000000}]}}
        """)
        #expect(snapshot.plan == "future_plan")
        #expect(snapshot.credits?.balance == "12.50")
        #expect(snapshot.resetCredits?.expirations == [Date(timeIntervalSince1970: 1_799_000_000)])
    }
}

@Suite struct AccountIsolation {
    @Test func twoAccountsRefreshRestartAndRemoveIndependently() async throws {
        let paths = temporaryPaths(), fake = FakeCodex()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let store = AccountStore(paths: paths, providers: [fake.client])
        fake.prepareLogin(alice)
        let a = try await store.add(.openAI) { _ in }
        fake.prepareLogin(bob)
        let b = try await store.add(.openAI) { _ in }

        await store.refresh(a)
        // 重启后仅靠索引和独立目录恢复。
        let restarted = AccountStore(paths: paths, providers: [fake.client])
        await restarted.refresh(b)
        var states = await restarted.accounts
        #expect(states.map(\.id) == [a, b])
        // 未刷新的账号显示上次保存的数据，状态仍为待刷新。
        #expect(states[0].status == .idle)
        #expect(states[0].snapshot?.windows.first?.usedPercent == 10)
        #expect(states[1].snapshot?.windows.first?.usedPercent == 70)

        try await restarted.remove(a)
        #expect(!FileManager.default.fileExists(atPath: restarted.home(for: a, service: .openAI).path))
        #expect(fake.methods(home: restarted.home(for: a, service: .openAI)).contains("account/logout"))
        #expect(!fake.methods(home: restarted.home(for: b, service: .openAI)).contains("account/logout"))
        await restarted.refresh(b)
        states = await restarted.accounts
        #expect(states.map(\.status) == [.ready])
    }

    @Test func interleavedRefreshesDoNotMix() async throws {
        let paths = temporaryPaths(), fake = FakeCodex()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let store = AccountStore(paths: paths, providers: [fake.client])
        var ids: [UUID] = []
        for index in 0..<4 {
            fake.prepareLogin(.init(userID: "u\(index)", email: "u\(index)@example.com",
                                    limits: FakeCodex.limits(index * 10), delay: .milliseconds(40 - index * 10)))
            ids.append(try await store.add(.openAI) { _ in })
        }
        await store.refreshAll()
        let states = await store.accounts
        #expect(states.map(\.id) == ids)
        #expect(states.map { $0.snapshot?.windows.first?.usedPercent } == [0, 10, 20, 30])
        #expect(fake.peak <= 2)
    }

    @Test func changedAccountFreezesWrites() async throws {
        let paths = temporaryPaths(), fake = FakeCodex()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let store = AccountStore(paths: paths, providers: [fake.client])
        fake.prepareLogin(alice)
        let id = try await store.add(.openAI) { _ in }
        fake.replaceAccount(home: store.home(for: id, service: .openAI), with: bob)
        await store.refresh(id)
        let state = await store.accounts[0]
        #expect(state.status == .identityMismatch)
        #expect(state.snapshot?.windows.first?.usedPercent == 10)
    }

    @Test func duplicateLoginIsRejectedAndCleanedUp() async throws {
        let paths = temporaryPaths(), fake = FakeCodex()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let store = AccountStore(paths: paths, providers: [fake.client])
        fake.prepareLogin(alice)
        let id = try await store.add(.openAI) { _ in }
        await #expect(throws: AccountFailure.duplicateAccount(id)) { try await store.add(.openAI) { _ in } }
        #expect(await store.accounts.map(\.id) == [id])
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.accountsDirectory.path) == [id.uuidString])
    }

    @Test func revokedLoginKeepsLastSnapshot() async throws {
        let paths = temporaryPaths(), fake = FakeCodex()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let store = AccountStore(paths: paths, providers: [fake.client])
        fake.prepareLogin(alice)
        let id = try await store.add(.openAI) { _ in }
        fake.replaceAccount(home: store.home(for: id, service: .openAI), with: nil)
        await store.refresh(id)
        #expect(await store.accounts[0].status == .signedOut)
        #expect(await store.accounts[0].snapshot != nil)
    }

    @Test func removalDuringRefreshDropsTheLateResult() async throws {
        let paths = temporaryPaths(), fake = FakeCodex()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let store = AccountStore(paths: paths, providers: [fake.client])
        var slow = alice
        slow.delay = .milliseconds(100)
        fake.prepareLogin(slow)
        let id = try await store.add(.openAI) { _ in }
        async let refresh: Void = store.refresh(id)
        try await Task.sleep(for: .milliseconds(20))
        try await store.remove(id)
        await refresh
        #expect(await store.accounts.isEmpty)
    }

    @Test func indexHoldsNoPlainIdentity() async throws {
        let paths = temporaryPaths(), fake = FakeCodex()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let store = AccountStore(paths: paths, providers: [fake.client])
        fake.prepareLogin(alice)
        _ = try await store.add(.openAI) { _ in }
        let text = try String(contentsOf: paths.accountsFile, encoding: .utf8)
        #expect(!text.contains("alice@") && !text.contains("user-a"))
        let mode = try FileManager.default.attributesOfItem(atPath: paths.accountsFile.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
}

@Suite struct LoginSafety {
    private func home() -> URL { temporaryPaths().root }

    @Test func wrongConfigurationDirectoryStopsBeforeReadingAccount() async throws {
        let fake = FakeCodex(), home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        fake.reportedHome = "/Users/someone/.codex"
        await #expect(throws: CodexError.isolationViolated) { try await fake.client.refresh(home: home) }
        #expect(fake.methods(home: home) == ["initialize"])
    }

    @Test(arguments: ["http://auth.openai.com/x", "https://openai.com.evil.test/x", "https://auth.openai.com@evil.test/", "file:///etc/passwd"])
    func untrustedLoginAddressIsNeverOpened(address: String) async throws {
        let fake = FakeCodex(), home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        fake.loginURL = address
        await #expect(throws: CodexError.untrustedLoginURL) {
            try await fake.client.signIn(home: home) { _ in Issue.record("opened \(address)") }
        }
    }

    @Test func abandonedLoginTimesOutAndIsCancelled() async throws {
        let fake = FakeCodex(), home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        fake.completesLogin = false
        await #expect(throws: CodexError.loginTimedOut) { try await fake.client.signIn(home: home) { _ in } }
        #expect(fake.methods(home: home).last == "account/login/cancel")
    }

    @Test func plaintextCredentialIsRejected() async throws {
        let fake = FakeCodex(), home = home()
        defer { try? FileManager.default.removeItem(at: home) }
        try AppPaths.createPrivateDirectory(home)
        try Data("{}".utf8).write(to: home.appendingPathComponent("auth.json"))
        await #expect(throws: CodexError.plaintextCredential) { try await fake.client.refresh(home: home) }
    }

    @Test func childEnvironmentExcludesAmbientCredentials() {
        setenv("OPENAI_API_KEY", "ambient", 1)
        defer { unsetenv("OPENAI_API_KEY") }
        let environment = CodexAccountClient.environment(home: URL(fileURLWithPath: "/x"), searchPath: "/usr/bin")
        #expect(environment["OPENAI_API_KEY"] == nil)
        #expect(environment["CODEX_HOME"] == "/x")
    }
}

/// 用真实子进程覆盖崩溃、无响应和进程组回收。
@Suite struct ProcessFailures {
    private func client(_ script: String, home: URL) -> CodexAccountClient {
        CodexAccountClient(launch: { home in
            ProcessTransport(process: try ChildProcess(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                environment: ["PATH": "/usr/bin:/bin"], currentDirectory: home))
        }, requestTimeout: .milliseconds(400))
    }

    @Test func crashReportsDisconnection() async throws {
        let home = temporaryPaths().root
        defer { try? FileManager.default.removeItem(at: home) }
        await #expect(throws: CodexError.disconnected) {
            try await client("read line; exit 3", home: home).refresh(home: home)
        }
    }

    @Test func hangTimesOutAndLeavesNoGrandchild() async throws {
        let home = temporaryPaths().root
        defer { try? FileManager.default.removeItem(at: home) }
        // 忽略 TERM 并留下孙进程，必须整组回收。
        let script = "trap '' TERM; sleep 300 & echo $! > pid; while :; do sleep 1; done"
        // 初始化使用默认 20 秒超时，这里直接验证传输层回收。
        try AppPaths.createPrivateDirectory(home)
        let process = try ChildProcess(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                                       environment: ["PATH": "/usr/bin:/bin"], currentDirectory: home)
        try await Task.sleep(for: .milliseconds(200))
        let text = try String(contentsOf: home.appendingPathComponent("pid"), encoding: .utf8)
        let grandchild = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(grandchild, 0) == 0)
        await process.shutdown(grace: .milliseconds(100))
        try await Task.sleep(for: .milliseconds(100))
        #expect(kill(grandchild, 0) == -1 && errno == ESRCH)
    }
}

private let codexInstalled = ExecutableResolver().resolve("codex") != nil

@Suite(.enabled(if: codexInstalled, "本机未安装 Codex CLI")) struct RealCodexCLI {
    @Test func signedOutProbeUsesIsolatedHome() async throws {
        let home = temporaryPaths().root
        defer { try? FileManager.default.removeItem(at: home) }
        await #expect(throws: CodexError.notSignedIn) {
            try await CodexAccountClient.system().refresh(home: home)
        }
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("auth.json").path))
    }

    /// 会在登录钥匙串中短暂写入一个假密钥，因此需要显式开启。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKSPACE_TEST_KEYCHAIN"] == "1"))
    func keychainEntriesAreSeparatedByHome() async throws {
        let root = temporaryPaths().root
        defer { try? FileManager.default.removeItem(at: root) }
        let homeA = root.appendingPathComponent("a"), homeB = root.appendingPathComponent("b")
        let resolver = ExecutableResolver()
        let installed = try #require(resolver.resolve("codex"))
        let executable = CodexAccountClient.nativeExecutable(for: installed) ?? installed
        func server(_ home: URL) async throws -> CodexAppServer {
            try AppPaths.createPrivateDirectory(home)
            let process = try ChildProcess(
                executable: executable,
                arguments: ["app-server", "-c", "cli_auth_credentials_store=\"keyring\""],
                environment: CodexAccountClient.environment(home: home, searchPath: resolver.searchPath),
                currentDirectory: home)
            let server = CodexAppServer(transport: ProcessTransport(process: process))
            try await server.start(expectedHome: home)
            return server
        }
        struct Reply: Decodable { init(from decoder: any Decoder) throws {} }
        let first = try await server(homeA)
        let _: Reply = try await first.request(
            "account/login/start", ["type": "apiKey", "apiKey": "sk-workspace-test-not-a-real-key"])
        await first.close()

        let a = try await server(homeA), b = try await server(homeB)
        let readA: CodexWire.AccountResponse = try await a.request("account/read", [String: String]())
        let readB: CodexWire.AccountResponse = try await b.request("account/read", [String: String]())
        let _: Reply = try await a.request("account/logout")
        await a.close()
        await b.close()
        #expect(readA.account?.type == "apiKey")
        #expect(readB.account == nil)
        #expect(!FileManager.default.fileExists(atPath: homeA.appendingPathComponent("auth.json").path))
    }
}
