import Foundation
@testable import ProviderClaude
import Testing
import WorkspaceCore

private func parse(_ json: String) throws -> QuotaSnapshot {
    let usage = try JSONDecoder().decode(ClaudeWire.Usage.self, from: Data(json.utf8))
    return try #require(usage.rateLimits).snapshot(plan: usage.subscriptionType, sampledAt: Date(timeIntervalSince1970: 0))
}

@Suite struct UsageParsing {
    @Test func everyVisibleWindowIsKeptOnce() throws {
        let snapshot = try parse("""
        {"subscription_type":"max","rate_limits_available":true,"rate_limits":{
          "five_hour":{"utilization":42,"utilization_precise":41.6,"resets_at":"2026-12-23T10:00:00.123456+00:00"},
          "seven_day":{"utilization":100,"utilization_precise":99.9,"resets_at":"2026-12-28T00:00:00Z"},
          "seven_day_opus":null,"seven_day_sonnet":{"utilization":7,"resets_at":null},
          "model_scoped":[{"display_name":"Sonnet","utilization":7,"resets_at":null},{"display_name":"Fable","utilization":null,"resets_at":null}],
          "extra_usage":{"is_enabled":true,"monthly_limit":5000,"used_credits":1234,"utilization":24.7,"currency":"usd"}}}
        """)
        #expect(snapshot.plan == "max")
        #expect(snapshot.sharedWindows.map(\.period) == [.fiveHours, .week])
        #expect(snapshot.sharedWindows.map(\.usedPercent) == [41.6, 100])
        #expect(snapshot.windows[0].resetsAt == Date(timeIntervalSince1970: 1_798_020_000))
        #expect(snapshot.windows.compactMap(\.poolName) == ["Sonnet", "Fable"])
        #expect(snapshot.windows.last?.usedPercent == nil)
        #expect(snapshot.spending?.used == "USD 12.34" && snapshot.spending?.limit == "USD 50.00")
    }

    @Test func amountsFollowTheCurrencyAndNeverGuess() {
        #expect(ClaudeWire.RateLimits.money(1234, "JPY") == "JPY 1234")
        #expect(ClaudeWire.RateLimits.money(1234, nil).contains("货币未提供"))
    }

    @Test func disabledExtraUsageIsNotShownAsZero() throws {
        let snapshot = try parse("""
        {"rate_limits_available":true,"rate_limits":{"seven_day":{"utilization":1,"resets_at":null},
          "extra_usage":{"is_enabled":false,"monthly_limit":null,"used_credits":null,"utilization":null}}}
        """)
        #expect(snapshot.spending == nil)
        #expect(snapshot.sharedWindows.map(\.period) == [.week])
    }
}

/// 用脚本代替 Claude Code，行为由目录中的文件决定，走真实子进程。
private struct FakeClaude {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-claude-\(UUID().uuidString)")
    var home: URL { root.appendingPathComponent("claude") }

    static let usage = #"{"subscription_type":"pro","rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":30,"resets_at":null}}}"#

    func client(usage: String = usage, status: String? = nil, login: String = "exit 0", unsupported: Bool = false,
                usageDelay: String = "0", loginTimeout: Duration = .seconds(5), requestTimeout: Duration = .seconds(5)) -> ClaudeAccountClient {
        let status = status ?? #"{"loggedIn":true,"authMethod":"claude.ai","email":"A@example.com","orgId":"org","configDirectory":"\#(home.path)"}"#
        let reply = unsupported
            ? #"{"type":"control_response","response":{"subtype":"error","request_id":"usage","error":"Unsupported control request subtype: get_usage"}}"#
            : #"{"type":"control_response","response":{"subtype":"success","request_id":"usage","response":\#(usage)}}"#
        let script = """
        echo "$*" >> '\(root.path)/calls'
        case "$1 $2" in
        "auth status") echo '\(status)'; exit 1;;
        "auth login") \(login);;
        "auth logout") exit 0;;
        esac
        read -r line; echo "$line" >> '\(root.path)/stdin'
        echo '{"type":"system"}'
        echo '{"type":"control_response","response":{"subtype":"success","request_id":"init","response":{}}}'
        read -r line; echo "$line" >> '\(root.path)/stdin'
        sleep \(usageDelay)
        echo '\(reply)'
        cat >> '\(root.path)/stdin'
        """
        return ClaudeAccountClient(launch: { arguments, _, directory in
            try ChildProcess(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script, "claude"] + arguments,
                             environment: ["PATH": "/usr/bin:/bin"], currentDirectory: directory)
        }, loginTimeout: loginTimeout, requestTimeout: requestTimeout)
    }

    func text(_ name: String) -> String { (try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite struct ClaudeClient {
    @Test func signInThenReadsUsageWithoutSendingAMessage() async throws {
        let fake = FakeClaude()
        defer { fake.remove() }
        let reading = try await fake.client().signIn(home: fake.home) { _ in Issue.record("不应由本应用打开地址") }
        #expect(reading.userID == "a@example.com" && reading.workspaceID == "org")
        #expect(reading.snapshot.sharedWindows.first?.usedPercent == 30)
        let sent = fake.text("stdin")
        #expect(sent.contains("get_usage") && sent.contains(#""skip_behaviors":true"#))
        #expect(!sent.contains(#""type":"user""#))
    }

    @Test func failuresAreDistinguished() async throws {
        let fake = FakeClaude()
        defer { fake.remove() }
        func expect(_ failure: AccountFailure, _ client: ClaudeAccountClient) async {
            await #expect(throws: failure) { try await client.refresh(home: fake.home) }
        }
        await expect(.signedOut, fake.client(status: #"{"loggedIn":false,"authMethod":"none","configDirectory":"\#(fake.home.path)"}"#))
        await expect(.isolationViolated, fake.client(status: #"{"loggedIn":true,"authMethod":"claude.ai","configDirectory":"/Users/someone/.claude"}"#))
        await expect(.unsupportedAccount, fake.client(status: #"{"loggedIn":true,"authMethod":"api_key","configDirectory":"\#(fake.home.path)"}"#))
        await expect(.clientOutdated, fake.client(unsupported: true))
        await expect(.unsupportedAccount, fake.client(usage: #"{"rate_limits_available":false,"rate_limits":null}"#))
        // 有套餐但本次没取到，不能当作 0。
        await expect(.network, fake.client(usage: #"{"rate_limits_available":true,"rate_limits":null}"#))
        await expect(.unreadable, fake.client(usage: #"{"rate_limits_available":true,"rate_limits":{}}"#))
    }

    @Test func plaintextCredentialStopsBeforeReadingUsage() async throws {
        let fake = FakeClaude()
        defer { fake.remove() }
        try AppPaths.createPrivateDirectory(fake.home)
        try Data("{}".utf8).write(to: fake.home.appendingPathComponent(".credentials.json"))
        await #expect(throws: AccountFailure.plaintextCredential) { try await fake.client().refresh(home: fake.home) }
        #expect(!fake.text("calls").contains("stream-json"))
    }

    @Test func loginFailureTimeoutAndCancellation() async throws {
        let fake = FakeClaude()
        defer { fake.remove() }
        await #expect(throws: AccountFailure.loginFailed) {
            try await fake.client(login: "exit 1").signIn(home: fake.home) { _ in }
        }
        await #expect(throws: AccountFailure.loginTimedOut) {
            try await fake.client(login: "sleep 60", loginTimeout: .milliseconds(200)).signIn(home: fake.home) { _ in }
        }
        let task = Task { try await fake.client(login: "sleep 60", loginTimeout: .seconds(60)).signIn(home: fake.home) { _ in } }
        try await Task.sleep(for: .milliseconds(300))
        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test func silentClientTimesOut() async throws {
        let fake = FakeClaude()
        defer { fake.remove() }
        let client = fake.client(usageDelay: "60", requestTimeout: .milliseconds(500))
        do {
            _ = try await client.refresh(home: fake.home)
            Issue.record("应当超时")
        } catch { #expect(client.failure(for: error) == .noResponse) }
    }

    @Test func childEnvironmentExcludesAmbientCredentials() {
        let names = ["ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_SECURESTORAGE_CONFIG_DIR"]
        names.forEach { setenv($0, "ambient", 1) }
        defer { names.forEach { unsetenv($0) } }
        let environment = ClaudeAccountClient.environment(home: URL(fileURLWithPath: "/x"), searchPath: "/usr/bin")
        #expect(names.allSatisfy { environment[$0] == nil })
        #expect(environment["CLAUDE_CONFIG_DIR"] == "/x")
    }
}

private let claudeInstalled = ExecutableResolver().resolve("claude") != nil

/// 真实客户端，未登录的独立目录。不打开浏览器，不访问默认配置。
@Suite(.enabled(if: claudeInstalled, "本机未安装 Claude Code")) struct RealClaudeCode {
    @Test func signedOutProbeUsesIsolatedHome() async throws {
        let fake = FakeClaude()
        defer { fake.remove() }
        await #expect(throws: AccountFailure.signedOut) { try await ClaudeAccountClient.system().refresh(home: fake.home) }
        try await ClaudeAccountClient.system().signOut(home: fake.home)
    }

    /// 直接验证控制请求仍受支持。未登录时应明确回答不适用，而不是报错。
    @Test func usageRequestIsSupportedWithoutLogin() async throws {
        let fake = FakeClaude()
        defer { fake.remove() }
        let usage = try await ClaudeAccountClient.system().usage(home: fake.home)
        #expect(!usage.rateLimitsAvailable && usage.rateLimits == nil)
    }
}
