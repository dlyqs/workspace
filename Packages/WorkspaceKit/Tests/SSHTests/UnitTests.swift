import Foundation
@testable import SSHKit
import Testing
@testable import WorkbenchKit
import WorkspaceCore

private let target = SSHTarget(user: "deploy", host: "10.0.0.2", port: 22)
private let fingerprint = "SHA256:" + String(repeating: "a", count: 43)

@Suite struct PromptClassification {
    @Test func onlyTheExactPasswordPromptMatches() {
        #expect(AskPassPrompt.classify("deploy@10.0.0.2's password: ", target: target) == .password)
        for text in ["deploy@10.0.0.3's password: ", "root@10.0.0.2's password: ",
                     "(deploy@10.0.0.2) Password: ", "(deploy@10.0.0.2) deploy@10.0.0.2's password: ",
                     "deploy@10.0.0.2's password: \nVerification code: ", "Password: ", ""] {
            #expect(AskPassPrompt.classify(text, target: target) == .other(text))
        }
    }

    @Test func hostKeyAndPassphraseAreRecognised() {
        let text = """
        The authenticity of host '10.0.0.2 (10.0.0.2)' can't be established.
        ED25519 key fingerprint is \(fingerprint).
        This key is not known by any other names.
        Are you sure you want to continue connecting (yes/no/[fingerprint])? 
        """
        #expect(AskPassPrompt.classify(text, target: target)
            == .hostKey(.init(host: "10.0.0.2 (10.0.0.2)", keyType: "ED25519", fingerprint: fingerprint)))
        #expect(AskPassPrompt.classify("Enter passphrase for key '/k': ", target: target) == .keyPassphrase(path: "/k"))
        // 服务器可控的提示带有前缀，不能伪装成主机核对。
        if case .other = AskPassPrompt.classify("(deploy@10.0.0.2) " + text, target: target) {} else {
            Issue.record("spoofed host prompt accepted")
        }
    }
}

@Suite struct ProfileCommands {
    @Test(arguments: ["-oProxyCommand=evil", "a b", "", "user@host", "a\nb"])
    func hostileHostsAreRejected(host: String) {
        let profile = SSHProfile(name: "x", host: host, authentication: .agent)
        #expect(throws: SSHProfile.Problem.host) { try SSHCommand().arguments(for: profile) }
    }

    @Test func argumentsKeepStrictCheckingAndNeverContainSecrets() throws {
        let profile = SSHProfile(name: "x", host: "h", port: 2222, user: "u", authentication: .password)
        let arguments = try SSHCommand().arguments(for: profile)
        #expect(arguments.suffix(6) == ["-p", "2222", "-l", "u", "--", "h"])
        #expect(arguments.contains("StrictHostKeyChecking=ask"))
        #expect(arguments.contains("ControlPath=none"))
    }

    @Test func aliasResolvesToActualTarget() async throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).conf")
        defer { try? FileManager.default.removeItem(at: config) }
        try Data("Host box\n HostName 192.0.2.7\n User ops\n Port 2200\n StrictHostKeyChecking no\n".utf8).write(to: config)
        let command = SSHCommand(extraArguments: ["-F", config.path])
        let resolved = try await command.resolve(SSHProfile(name: "x", host: "box", authentication: .agent))
        #expect(resolved == SSHTarget(user: "ops", host: "192.0.2.7", port: 2200))
    }
}

@Suite struct BrokerAnswers {
    private let helper = URL(fileURLWithPath: "/usr/bin/true")

    @Test func passwordIsReleasedOnceAndOnlyToTheDirectChild() async throws {
        let broker = try AskPassBroker(target: target, helper: helper, savedPassword: { "secret" }, ask: { _ in nil })
        defer { broker.close() }
        #expect(await broker.answer("deploy@10.0.0.2's password: ", isDirect: false) == nil)
        #expect(await broker.answer("(deploy@10.0.0.2) Password: ", isDirect: true) == nil)
        #expect(await broker.answer("deploy@10.0.0.2's password: ", isDirect: true) == "secret")
        #expect(await broker.answer("deploy@10.0.0.2's password: ", isDirect: true) == nil)
        #expect(!broker.environment.values.contains { $0.contains("secret") })
    }

    @Test func socketDirectoryIsRemovedOnClose() async throws {
        let broker = try AskPassBroker(target: target, helper: helper, savedPassword: { nil }, ask: { _ in nil })
        let path = try #require(broker.environment[AskPassWire.socketVariable])
        #expect(FileManager.default.fileExists(atPath: path))
        broker.close()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!FileManager.default.fileExists(atPath: (path as NSString).deletingLastPathComponent))
    }
}

/// 写入登录钥匙串，需显式开启。使用独立服务名并在结束时清除。
@Suite(.enabled(if: ProcessInfo.processInfo.environment["WORKSPACE_TEST_KEYCHAIN"] == "1"))
struct KeychainBinding {
    @Test func passwordIsBoundToProfileAndTarget() throws {
        let store = PasswordStore(service: "app.workspace.tests.\(UUID().uuidString)")
        let a = UUID(), b = UUID()
        defer { try? store.removeAll(profile: a); try? store.removeAll(profile: b) }
        try store.save("one", profile: a, target: target)
        try store.save("two", profile: b, target: target)
        #expect(try store.password(profile: a, target: target) == "one")
        var moved = target
        moved.port = 2222
        #expect(try store.password(profile: a, target: moved) == nil)
        try store.save("three", profile: a, target: moved)
        #expect(try store.password(profile: a, target: target) == nil)
        try store.removeAll(profile: a)
        #expect(try store.password(profile: a, target: moved) == nil)
        #expect(try store.password(profile: b, target: target) == "two")
    }

    @Test @MainActor func editingTheTargetDropsTheOldPassword() async throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let passwords = PasswordStore(service: "app.workspace.tests.\(UUID().uuidString)")
        let library = SSHLibrary(store: SSHProfileStore(paths: paths), passwords: passwords,
                                 command: SSHCommand(extraArguments: ["-F", "none"]))
        var profile = SSHProfile(name: "x", host: "192.0.2.1", port: 22, user: "u", authentication: .password)
        defer { try? passwords.removeAll(profile: profile.id) }
        let original = SSHTarget(user: "u", host: "192.0.2.1", port: 22)
        try await library.save(profile, password: "secret-value")
        profile.name = "renamed"
        try await library.save(profile, password: nil)
        #expect(try passwords.password(profile: profile.id, target: original) == "secret-value")
        #expect(try !String(contentsOf: paths.sshProfilesFile, encoding: .utf8).contains("secret-value"))
        profile.host = "192.0.2.9"
        try await library.save(profile, password: nil)
        #expect(try passwords.password(profile: profile.id, target: original) == nil)
        #expect(SSHProfileStore(paths: paths).load() == [profile])
    }
}

@Suite @MainActor struct RestoredPanel {
    @Test func sshPanelWaitsForTheUser() async throws {
        let panel = SSHPanel(
            profile: SSHProfile(name: "box", host: "192.0.2.1", authentication: .agent),
            environment: SSHEnvironment(helper: URL(fileURLWithPath: "/usr/bin/true"), savedPassword: { _, _ in nil }))
        panel.activate()
        try await Task.sleep(for: .milliseconds(100))
        #expect(panel.session.state == .disconnected)
        #expect(panel.closeWarning == nil)
    }
}
