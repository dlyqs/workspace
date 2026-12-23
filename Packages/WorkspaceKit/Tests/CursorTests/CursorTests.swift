import Foundation
@testable import ProviderCursor
import Testing
import WorkspaceCore

private func parse(_ json: String) throws -> QuotaSnapshot {
    try JSONDecoder().decode(CursorWire.Usage.self, from: Data(json.utf8)).snapshot(sampledAt: Date(timeIntervalSince1970: 0))
}

@Suite struct UsageParsing {
    @Test func weeklyPlanKeepsResetAndSpending() throws {
        let snapshot = try parse("""
        {"status":"ok","plan":"Super","period":"weekly","usedPercent":68.31,"resetsAt":"2026-12-23T10:00:00.5Z",
         "payAsYouGo":{"mode":"limited","usedCents":250,"limitCents":1000},"partialFailure":null}
        """)
        #expect(snapshot.plan == "Super")
        #expect(snapshot.sharedWindows.map(\.period) == [.week])
        #expect(snapshot.sharedWindows[0].usedPercent == 68.31)
        #expect(snapshot.sharedWindows[0].resetsAt == Date(timeIntervalSince1970: 1_798_020_000))
        #expect(snapshot.spending == SpendingLimit(used: "USD 2.50", limit: "USD 10.00", usedPercent: 25, resetsAt: nil))
    }

    @Test func monthlyAndUnknownPeriodsAreNotGuessed() throws {
        #expect(try parse(#"{"status":"ok","period":"monthly","usedPercent":1}"#).windows[0].period == .month)
        let unknown = try parse(#"{"status":"ok","period":"daily","usedPercent":0}"#).windows[0]
        #expect(unknown.period == .unknown && unknown.resetsAt == nil && unknown.usedPercent == 0)
    }

    @Test(arguments: [
        (#"{"status":"managedByTeam"}"#, AccountFailure.unsupportedAccount), (#"{"status":"modelEndpoint"}"#, .unsupportedAccount),
        (#"{"status":"future"}"#, .unreadable), (#"{"status":"ok","period":"weekly"}"#, .unreadable),
        (#"{"status":"ok","period":"weekly","usedPercent":5,"partialFailure":"stale"}"#, .network),
    ])
    func unusableReportsNeverBecomeZero(json: String, expected: AccountFailure) {
        #expect(throws: expected) { try parse(json) }
    }
}

/// 用脚本代替 grok，走真实子进程。
private struct FakeGrok {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-cursor-\(UUID().uuidString)")
    var home: URL { root.appendingPathComponent("cursor") }
    static let user = #"{"isAuthenticated":true,"userInfo":{"email":"a@example.com","userId":42}}"#

    func client(whoami: String = user, usage: String = #"echo '{"status":"ok","period":"weekly","usedPercent":30}'"#,
                address: String = "https://cursor.com/api/auth/login?x=1", login: String = "exit 0", storesLogin: Bool = true,
                loginTimeout: Duration = .seconds(5)) -> CursorAccountClient {
        let script = """
        case "$1" in
        login) echo 'Open this URL in a browser to sign in:' >&2; echo >&2; echo '  \(address)' >&2
          \(storesLogin ? "echo '{}' > '\(home.path)/.grok/auth.json'" : ":"); \(login);;
        whoami) printf '%s\\n' '\(whoami)';;
        usage) echo 'note: something' >&2; \(usage);;
        logout) exit 0;;
        esac
        """
        return CursorAccountClient(launch: { arguments, _, directory in
            try ChildProcess(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script, "grok"] + arguments,
                             environment: ["PATH": "/usr/bin:/bin"], currentDirectory: directory, mergesErrorOutput: true)
        }, loginTimeout: loginTimeout, requestTimeout: .seconds(5))
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private actor Opened { var urls: [URL] = []; func add(_ url: URL) { urls.append(url) } }

@Suite struct CursorClient {
    @Test func signInOpensTheOfficialAddressAndReadsUsage() async throws {
        let fake = FakeGrok(), opened = Opened()
        defer { fake.remove() }
        let reading = try await fake.client().signIn(home: fake.home) { await opened.add($0) }
        #expect(await opened.urls.map { $0.host() } == ["cursor.com"])
        #expect(reading.userID == "42" && reading.email == "a@example.com")
        #expect(reading.snapshot.sharedWindows.first?.usedPercent == 30)
    }

    @Test(arguments: ["https://cursor.com.evil.test/x", "http://cursor.com/x", "https://cursor.com@evil.test/"])
    func untrustedLoginAddressIsNeverOpened(address: String) async throws {
        let fake = FakeGrok()
        defer { fake.remove() }
        await #expect(throws: AccountFailure.untrustedLoginURL) {
            try await fake.client(address: address, login: "sleep 30").signIn(home: fake.home) { _ in Issue.record("opened \(address)") }
        }
    }

    @Test func failuresAreDistinguished() async throws {
        let fake = FakeGrok()
        defer { fake.remove() }
        func expect(_ failure: AccountFailure, _ client: CursorAccountClient) async {
            await #expect(throws: failure) { try await client.signIn(home: fake.home) { _ in } }
        }
        await expect(.isolationViolated, fake.client(storesLogin: false))
        await expect(.loginFailed, fake.client(login: "exit 1"))
        await expect(.loginTimedOut, fake.client(login: "sleep 30", loginTimeout: .milliseconds(300)))
        await expect(.signedOut, fake.client(whoami: #"{"isAuthenticated":false}"#))
        await expect(.unreadable, fake.client(whoami: #"{"isAuthenticated":true}"#))
        await expect(.signedOut, fake.client(usage: "echo 'Error: Not signed in.' >&2; exit 1"))
        await expect(.clientOutdated, fake.client(usage: "echo \"background service can't report usage yet\" >&2; exit 1"))
    }

    @Test func environmentIsolatesHomeAndAmbientCredentials() {
        let names = ["XAI_API_KEY", "CURSOR_API_KEY", "CURSOR_AUTH_TOKEN", "GROK_AUTH"]
        names.forEach { setenv($0, "ambient", 1) }
        defer { names.forEach { unsetenv($0) } }
        let environment = CursorAccountClient.environment(
            home: URL(fileURLWithPath: "/x"), runtime: URL(fileURLWithPath: "/r"), searchPath: "/usr/bin")
        #expect(names.allSatisfy { environment[$0] == nil })
        #expect(environment["HOME"] == "/x" && environment["GROK_HOME"] == "/x/.grok")
        #expect(environment["NO_OPEN_BROWSER"] == "1" && environment["GROK_SHARED_DAEMON"] == "0")
    }
}

private let grokInstalled = ExecutableResolver().resolve("grok") != nil

/// 真实客户端，未登录的独立目录。不打开浏览器，不访问默认配置。
@Suite(.enabled(if: grokInstalled, "本机未安装 Grok Build CLI")) struct RealGrokCLI {
    @Test func signedOutProbeUsesIsolatedHome() async throws {
        let fake = FakeGrok()
        defer { fake.remove() }
        let client = CursorAccountClient.system(runtime: fake.root.appendingPathComponent("runtime"))
        await #expect(throws: AccountFailure.signedOut) { try await client.refresh(home: fake.home) }
        try await client.signOut(home: fake.home)
    }
}
