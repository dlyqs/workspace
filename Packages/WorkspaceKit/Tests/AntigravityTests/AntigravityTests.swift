import Foundation
@testable import ProviderAntigravity
import Testing
import WorkspaceCore

private let now = Date(timeIntervalSince1970: 1_798_079_640) // 2026-12-24T02:34:00Z

private func parse(_ groups: String, status: String = "SUCCESS") throws -> QuotaSnapshot {
    try JSONDecoder().decode(AntigravityReport.self, from: Data(#"{"status":"\#(status)","response":"","command":{"name":"usage","data":{"groups":\#(groups)}}}"#.utf8))
        .snapshot(sampledAt: now)
}

@Suite struct ReportParsing {
    /// 结构取自 1.6.2 的真实输出。
    @Test func groupsBecomeSeparatePools() throws {
        let snapshot = try parse("""
        [{"name":"Gemini Models","description":"Models within this group: Gemini Neon","buckets":[
           {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.25,"reset_time":"2026-12-28T00:00:00Z"},
           {"id":"gemini-5h","window":"5h","remaining_fraction":0.6,"reset_time":"2026-12-24T05:00:00.5Z"}]},
         {"name":"Claude and GPT models","description":"Models within this group: Claude Opus 5.5, Claude Sonnet 5.5","buckets":[
           {"id":"3p-weekly","window":"weekly","remaining_fraction":1},{"id":"3p-5h","window":"5h","remaining_fraction":1}]}]
        """)
        #expect(snapshot.sharedWindows.map(\.period) == [.fiveHours, .week])
        #expect(snapshot.sharedWindows.map(\.usedPercent) == [40, 75])
        #expect(snapshot.sharedWindows.allSatisfy { $0.resetsAt != nil && $0.poolName == "Gemini 模型" })
        // 组名提到 GPT，但实际只列出 Claude。
        #expect(snapshot.windows.last?.poolName == "Claude 模型" && snapshot.windows.last?.usedPercent == 0 && snapshot.windows.last?.resetsAt == nil)
    }

    @Test func untouchedWindowsHaveNoRealResetTime() throws {
        let snapshot = try parse("""
        [{"name":"Gemini Models","buckets":[
           {"id":"gemini-weekly","window":"weekly","remaining_fraction":1,"reset_time":"2026-12-31T02:34:00Z"},
           {"id":"gemini-5h","window":"5h","remaining_fraction":1,"reset_time":"2026-12-24T05:00:00Z"}]}]
        """)
        #expect(snapshot.windows.map(\.resetsAt) == [Date(timeIntervalSince1970: 1_798_088_400), nil])
    }

    @Test func missingOrDisabledQuotaIsNeverZero() throws {
        let partial = try parse(#"[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly"},{"id":"gemini-5h","window":"5h","remaining_fraction":0.5,"disabled":true},{"id":"gemini-day","window":"daily","remaining_fraction":0.5}]}]"#)
        #expect(partial.windows.map(\.usedPercent) == [nil, 50] && partial.windows.map(\.period) == [.week, .unknown])
        #expect(throws: AccountFailure.unreadable) { try parse("[]") }
        #expect(throws: AccountFailure.unreadable) { try parse(#"[{"buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":1}]}]"#, status: "ERROR") }
    }
}

/// 用脚本代替官方命令行，走真实子进程。
private struct FakeCLI {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-antigravity-\(UUID().uuidString)")

    func source(versions: [String] = ["1.6.2"], signedIn: String? = "Signed in as A@example.com (Google OAuth).", keychain: Date? = Date()) -> AntigravitySource {
        let usage = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.5}]}]}}}"#
        let script = """
        echo "$0 $*" >> '\(root.path)/calls'
        case "$*" in
        --version) echo "$0";;
        "login --status") \(signedIn.map { "echo '\($0)'; exit 0" } ?? "exit 1");;
        "usage --json") echo '\(usage)';;
        *) echo "unexpected" >&2; exit 9;;
        esac
        """
        return AntigravitySource(storage: root.appendingPathComponent("app_storage.json"), candidates: { versions.map { URL(fileURLWithPath: "/\($0)") } },
                                 signedInSince: { keychain }, timeout: .seconds(5)) { executable, arguments in
            try ChildProcess(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script, executable.lastPathComponent] + arguments,
                             environment: ["PATH": "/usr/bin:/bin"], currentDirectory: root)
        }
    }

    var calls: [String] { ((try? String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    func prepare() throws { try AppPaths.createPrivateDirectory(root) }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite struct AntigravityLogin {
    @Test func skipsOutdatedCommandLineWithoutAskingItForUsage() async throws {
        let cli = FakeCLI()
        defer { cli.remove() }
        try cli.prepare()
        let reading = try await cli.source(versions: ["1.5.12", "1.5.22"]).read(allowsPrompt: false)
        #expect(reading.userID == "a@example.com" && reading.snapshot.windows.map(\.usedPercent) == [50])
        #expect(cli.calls == ["1.5.12 --version", "1.5.22 --version", "1.5.22 login --status", "1.5.22 usage --json"])
    }

    @Test func failuresAreDistinguishedAndNeverOpenALogin() async throws {
        let cli = FakeCLI()
        defer { cli.remove() }
        try cli.prepare()
        await #expect(throws: AccountFailure.clientNotFound) { try await cli.source(versions: []).read(allowsPrompt: false) }
        await #expect(throws: AccountFailure.clientOutdated) { try await cli.source(versions: ["1.5.12"]).read(allowsPrompt: false) }
        await #expect(throws: AccountFailure.signedOut) { try await cli.source(signedIn: nil).read(allowsPrompt: false) }
        await #expect(throws: AccountFailure.unsupportedAccount) { try await cli.source(signedIn: "Signed in with a Gemini API key.").read(allowsPrompt: false) }
        #expect(!cli.calls.contains { $0.contains("usage") })
    }

    @Test func accountSwitchIsNoticedFromTheApp() throws {
        let cli = FakeCLI()
        defer { cli.remove() }
        try cli.prepare()
        func write(_ email: String) throws {
            try Data(#"{"agy.onboarding.lastLoginUsername":"\#(email)","projectsOrder":[]}"#.utf8).write(to: cli.root.appendingPathComponent("app_storage.json"))
        }
        #expect(cli.source(keychain: nil).login() == nil)
        // 只用命令行、没有桌面应用时也能发现登录。
        #expect(cli.source().login()?.identity == "cli")
        try write("A@example.com")
        #expect(cli.source().login()?.identity == "a@example.com")
        try write("b@example.com")
        #expect(cli.source().login()?.identity == "b@example.com")
    }

    /// 用本机真实登录核对。只在 WORKSPACE_TEST_LOCAL=1 时运行，不输出身份信息。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKSPACE_TEST_LOCAL"] == "1"))
    func realLoginReportsQuota() async throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-antigravity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let source = AntigravitySource.system(workDirectory: work)
        let login = try #require(source.login())
        let reading = try await source.read(allowsPrompt: false)
        print("Antigravity", "身份一致:", login.identity == reading.userID, reading.snapshot.windows.map { "\($0.poolName ?? "-") \($0.period.key) 已用 \($0.usedPercent ?? -1) 重置 \($0.resetsAt.map { "\($0)" } ?? "无")" })
        #expect(!reading.snapshot.sharedWindows.isEmpty)
    }
}
