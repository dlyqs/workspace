import Foundation
@testable import ProviderOpenAI
import Testing
import WorkspaceCore

@Suite struct CodexLocalLogin {
    private func token(_ user: String) -> String {
        "h.\(Data(#"{"sub":"\#(user)"}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")).s"
    }

    @Test func defaultLoginIsReadWithoutChangingPermissions() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-codex-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let fake = FakeCodex(), source = CodexLocalSource(home: home, reader: fake.client)
        func write(_ json: String) throws { try Data(json.utf8).write(to: home.appendingPathComponent("auth.json")) }
        #expect(source.login() == nil)
        try write(#"{"OPENAI_API_KEY":"k","tokens":null}"#)
        #expect(source.login() == nil)
        try write(#"{"tokens":{"id_token":"\#(token("auth0|a"))","account_id":"w1"},"last_refresh":"t1"}"#)
        #expect(source.login() == LocalLogin(identity: "auth0|a/w1", revision: "t1"))

        // 默认目录用文件保存凭据是正常情况，与本应用的独立目录不同。
        fake.replaceAccount(home: home, with: .init(userID: "a", email: "a@example.com", limits: FakeCodex.limits(10)))
        let reading = try await source.read(allowsPrompt: false)
        #expect(reading.userID == "a" && !reading.snapshot.windows.isEmpty)
        #expect(fake.methods(home: home).allSatisfy { !$0.contains("login") && !$0.contains("logout") })
        #expect(try FileManager.default.attributesOfItem(atPath: home.path)[.posixPermissions] as? Int == 0o755)
        fake.replaceAccount(home: home, with: nil)
        await #expect {
            try await source.read(allowsPrompt: false)
        } throws: { source.failure(for: $0) == .signedOut }
    }

    @Test func zeroCreditsAreNotShown() throws {
        func credits(_ json: String) throws -> CreditBalance? {
            try JSONDecoder().decode(CodexWire.RateLimits.self, from: Data(#"{"rateLimits":{"credits":\#(json)}}"#.utf8))
                .snapshot(accountPlan: nil, sampledAt: Date()).credits
        }
        #expect(try credits(#"{"hasCredits":false,"unlimited":false,"balance":"0E-10"}"#) == nil)
        #expect(try credits(#"{"hasCredits":false,"unlimited":false,"balance":"3.2"}"#)?.balance == "3.2")
        #expect(try credits(#"{"hasCredits":false,"unlimited":true,"balance":null}"#)?.unlimited == true)
    }

    /// 用本机真实登录核对。只在 WORKSPACE_TEST_LOCAL=1 时运行，不输出身份信息。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKSPACE_TEST_LOCAL"] == "1"))
    func realLoginReportsQuota() async throws {
        let source = CodexLocalSource.system()
        try #require(source.login() != nil)
        let snapshot = try await source.read(allowsPrompt: false).snapshot
        print("ChatGPT", snapshot.plan ?? "-", snapshot.windows.map { ($0.period.key, $0.usedPercent ?? -1) }, "可用重置", snapshot.resetCredits?.availableCount ?? 0)
        #expect(!snapshot.sharedWindows.isEmpty)
    }
}
