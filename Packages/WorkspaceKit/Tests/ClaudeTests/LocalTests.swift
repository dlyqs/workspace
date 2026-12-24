import Foundation
@testable import ProviderClaude
import Testing
@testable import WorkspaceCore

/// 按 Claude 应用的格式写出配置文件，令牌用固定密码加密。
private struct FakeClaudeApp {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-claude-app-\(UUID().uuidString)")
    var file: URL { root.appendingPathComponent("config.json") }
    static let password = Data("secret".utf8)
    static let scope = "https://api.anthropic.com:user:inference user:profile user:sessions:claude_code"
    static let profile = """
    {"account":{"uuid":"ACC","email":"A@example.com"},"organization":{"uuid":"ORG","organization_type":"claude_max","rate_limit_tier":"default_claude_max_5x"}}
    """
    static let usage = """
    {"five_hour":{"utilization":12.5,"resets_at":"2026-12-24T12:00:00.123+00:00"},"seven_day":{"utilization":30,"resets_at":null},
     "limits":[null,{"kind":"session","percent":11,"scope":null},
       {"kind":"weekly_scoped","group":"weekly","percent":5,"resets_at":"2026-12-28T00:00:00Z","scope":{"model":{"id":null,"display_name":"Fable"}}}],
     "extra_usage":{"is_enabled":null},
     "cedar_ember":{"eligible":true,"grants":[
       {"resets_left":2,"starts_at":null,"ends_at":"2099-01-02T00:00:00Z","paused":false},
       {"resets_left":1,"starts_at":null,"ends_at":"2020-01-01T00:00:00Z","paused":false},
       {"resets_left":1,"ends_at":null,"paused":true},{"resets_left":"x"}]}}
    """

    func write(_ entries: [String: (token: String, minutes: Double)], account: String = "acc", organization: String = "org") throws {
        try AppPaths.createPrivateDirectory(root)
        let tokens = entries.mapValues { ["token": $0.token, "refreshToken": "r", "expiresAt": (Date().timeIntervalSince1970 + $0.minutes * 60) * 1000] as [String: Any] }
        let encrypted = SafeStorage.encrypt(try JSONSerialization.data(withJSONObject: tokens), key: SafeStorage.key(from: Self.password))
        try JSONSerialization.data(withJSONObject: [
            "lastKnownAccountUuid": account, "lastActiveOrgUuid": organization, "oauth:tokenCacheV2": encrypted.base64EncodedString(),
        ]).write(to: file)
    }

    /// `sent` 记录收到的请求，用于确认只发往正式服务。
    func source(status: Int = 200, sent: Requests = Requests(), consent: Bool = true) -> ClaudeAppSource {
        ClaudeAppSource(configuration: file, storage: SafeStorage(service: "s", accounts: ["old", "a"], memory: KeyMemory(load: { _ in nil }, save: { _, _ in }, forget: { _ in })) { _, account, allowsPrompt in
            guard account == "a" else { return (errSecItemNotFound, nil) }
            return consent || allowsPrompt ? (errSecSuccess, Self.password) : (errSecInteractionNotAllowed, nil)
        }, http: AccountHTTP { request in
            sent.add(request)
            return (Data((request.url!.path.hasSuffix("profile") ? Self.profile : Self.usage).utf8), status)
        })
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private final class Requests: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URLRequest] = []
    func add(_ request: URLRequest) { lock.withLock { values.append(request) } }
    var all: [URLRequest] { lock.withLock { values } }
}

@Suite struct ClaudeAppLogin {
    @Test func usesOnlyTheCurrentAccountsProfileToken() async throws {
        let app = FakeClaudeApp(), sent = Requests()
        defer { app.remove() }
        try app.write([
            "acct:acc|client:org:\(FakeClaudeApp.scope)": ("good", 60),
            "acct:other|client:org:\(FakeClaudeApp.scope)": ("other-account", 600),
            "acct:acc|client:org2:\(FakeClaudeApp.scope)": ("other-org", 600),
            "acct:acc|client:org:https://api.anthropic.com:user:inference": ("no-profile", 600),
            "acct:acc|client:org:https://evil.example.com:user:profile": ("other-host", 600),
        ])
        let source = app.source(sent: sent)
        #expect(source.login()?.identity == "acc/org")
        let reading = try await source.read(allowsPrompt: false)
        #expect(sent.all.count == 2)
        #expect(sent.all.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer good" && $0.url?.host() == "api.anthropic.com" })
        // 与 Claude Code 的身份口径一致，才能合并为同一账号。
        #expect(reading.userID == "a@example.com" && reading.workspaceID == "ORG")
        #expect(reading.snapshot.plan == "max 5x")
        #expect(reading.snapshot.sharedWindows.map(\.usedPercent) == [12.5, 30])
        #expect(reading.snapshot.windows.last?.poolName == "Fable" && reading.snapshot.windows.last?.usedPercent == 5)
        #expect(reading.snapshot.resetCredits?.availableCount == 2 && reading.snapshot.resetCredits?.expirations.count == 2)
        #expect(reading.snapshot.spending == nil)
    }

    @Test func reasonForMissingResetsIsKept() throws {
        func snapshot(_ block: String) throws -> QuotaSnapshot {
            try JSONDecoder().decode(ClaudeWire.UsageReport.self, from: Data(#"{"seven_day":{"utilization":1,"resets_at":null}\#(block)}"#.utf8))
                .snapshot(plan: nil, sampledAt: Date())
        }
        #expect(try snapshot(#","cedar_ember":{"eligible":false,"ineligible_reason":"no_grant"}"#).resetCreditsUnavailable == "no_grant")
        #expect(try snapshot(#","cedar_ember":null"#).resetCreditsUnavailable == "absent")
        let none = try snapshot(#","cedar_ember":{"eligible":true,"grants":[]}"#)
        #expect(none.resetCredits?.availableCount == 0 && none.resetCreditsUnavailable == nil)
    }

    @Test func failuresTellTheUserWhatToDo() async throws {
        let app = FakeClaudeApp()
        defer { app.remove() }
        let key = "client:org:\(FakeClaudeApp.scope)"
        #expect(app.source().login() == nil)
        await #expect(throws: AccountFailure.signedOut) { try await app.source().read(allowsPrompt: false) }
        try app.write([key: ("good", 60)])
        await #expect(throws: AccountFailure.consentRequired) { try await app.source(consent: false).read(allowsPrompt: false) }
        _ = try await app.source(consent: false).read(allowsPrompt: true)
        await #expect(throws: AccountFailure.waitingForClient) { try await app.source(status: 401).read(allowsPrompt: false) }
        await #expect(throws: AccountFailure.rateLimited) { try await app.source(status: 429).read(allowsPrompt: false) }
        // 重定向不跟随，凭据不会被带走。
        await #expect(throws: AccountFailure.unreadable) { try await app.source(status: 302).read(allowsPrompt: false) }
        try app.write([key: ("expired", -5)])
        await #expect(throws: AccountFailure.waitingForClient) { try await app.source().read(allowsPrompt: false) }
    }
}

@Suite struct ClaudeCodeLogin {
    @Test func defaultLoginIsReadWithoutTouchingItsDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-claude-code-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent(".claude"), work = root.appendingPathComponent("probe")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        // 用户的凭据可能存在文件中，不能因此拒绝。
        try Data("{}".utf8).write(to: home.appendingPathComponent(".credentials.json"))
        let script = """
        case "$1 $2" in "auth status") echo '{"loggedIn":true,"authMethod":"claude.ai","email":"A@example.com","orgId":"ORG","configDirectory":"\(home.path)"}'; exit 0;; esac
        read -r line; echo '{"type":"control_response","response":{"subtype":"success","request_id":"init","response":{}}}'
        read -r line; echo '{"type":"control_response","response":{"subtype":"success","request_id":"usage","response":{"subscription_type":"pro","rate_limits_available":true,"rate_limits":{"seven_day":{"utilization":20,"resets_at":null}}}}}'
        cat > /dev/null
        """
        let source = ClaudeCodeSource(home: root, reader: ClaudeAccountClient(launch: { arguments, _, directory in
            #expect(directory.lastPathComponent == "probe")
            return try ChildProcess(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script, "claude"] + arguments,
                                    environment: ["PATH": "/usr/bin:/bin"], currentDirectory: directory)
        }, workDirectory: work, requestTimeout: .seconds(5)))
        #expect(source.login() == nil)
        try Data(#"{"oauthAccount":{"accountUuid":"ACC","organizationUuid":"ORG"},"projects":{}}"#.utf8).write(to: root.appendingPathComponent(".claude.json"))
        // 与 Claude 应用登录同一账号时身份相同。
        #expect(source.login()?.identity == "acc/org")
        let reading = try await source.read(allowsPrompt: false)
        #expect(reading.userID == "a@example.com" && reading.snapshot.sharedWindows.map(\.usedPercent) == [20])
        // 该渠道不含可用重置，须说明而不是当作没有。
        #expect(reading.snapshot.resetCreditsUnavailable == "claude_code")
        #expect(try FileManager.default.attributesOfItem(atPath: home.path)[.posixPermissions] as? Int == 0o755)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("work").path))
    }

    @Test func onlyTeamsShowTheirName() {
        #expect(ClaudeIdentity.teamName("Acme", plan: "team") == "Acme" && ClaudeIdentity.teamName("Acme", plan: "enterprise") == "Acme")
        #expect(ClaudeIdentity.teamName("a@example.com's Organization", plan: "pro") == nil && ClaudeIdentity.teamName("a@b.c's", plan: "team") == nil)
    }

    @Test func defaultLoginNeverReceivesAConfigDirectory() {
        #expect(ClaudeAccountClient.environment(home: nil, searchPath: "/bin")["CLAUDE_CONFIG_DIR"] == nil)
        #expect(ClaudeAccountClient.environment(home: URL(fileURLWithPath: "/x"), searchPath: "/bin")["CLAUDE_CONFIG_DIR"] == "/x")
    }
}
