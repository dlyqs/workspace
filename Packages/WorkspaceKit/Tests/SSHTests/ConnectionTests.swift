import Foundation
@testable import SSHKit
import Testing
import WorkspaceCore
@testable import WorkbenchKit

private final class BundleMarker {}

/// 构建产物目录中的真实应答程序。
private let helper = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("SSHAskPass")

@MainActor
private func wait(_ limit: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + limit
    while !condition() {
        if ContinuousClock.now > deadline { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

/// 临时目录与其中的密钥、known_hosts。不读写用户的 ~/.ssh。
private struct Sandbox {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ws-ssh-\(UUID().uuidString)")
        try AppPaths.createPrivateDirectory(root)
    }
    func path(_ name: String) -> String { root.appendingPathComponent(name).path }
    var command: SSHCommand {
        SSHCommand(extraArguments: ["-F", "none", "-o", "UserKnownHostsFile=\(path("known_hosts"))",
                                    "-o", "GlobalKnownHostsFile=/dev/null", "-o", "IdentityAgent=none"])
    }
    func makeKey(_ name: String, passphrase: String = "") async throws -> String {
        let process = try ChildProcess(
            executable: URL(fileURLWithPath: "/usr/bin/ssh-keygen"),
            arguments: ["-q", "-t", "ed25519", "-N", passphrase, "-f", path(name)],
            environment: ["PATH": "/usr/bin:/bin"], currentDirectory: root)
        #expect(await process.waitForExit() == 0)
        return path(name)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@MainActor private final class Answers {
    var questions: [SSHQuestion] = []
    var trustHost = true
    var typed: String?
    func answer(_ question: SSHQuestion) -> String? {
        questions.append(question)
        switch question {
        case .verifyHost: return trustHost ? "ok" : nil
        default: return typed
        }
    }
}

@MainActor
private func makeSession(_ sandbox: Sandbox, port: Int, user: String, authentication: SSHProfile.Authentication,
                         password: String? = nil, answers: Answers) -> SSHSession {
    let session = SSHSession(
        profile: SSHProfile(name: "test", host: "127.0.0.1", port: port, user: user, authentication: authentication),
        environment: SSHEnvironment(command: sandbox.command, helper: helper, savedPassword: { _, _ in password }))
    session.ask = { answers.answer($0) }
    return session
}

/// 系统自带 sshd，以当前用户在本机高位端口运行，只允许临时密钥。
@Suite(.serialized) @MainActor struct KeyConnections {
    private func startServer(_ sandbox: Sandbox, port: Int, hostKey: String) throws -> ChildProcess {
        let config = """
        ListenAddress 127.0.0.1
        Port \(port)
        HostKey \(hostKey)
        AuthorizedKeysFile \(sandbox.path("client")).pub
        PidFile none
        UsePAM no
        StrictModes no
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        PermitUserRC no
        DisableForwarding yes
        SetEnv HOME=\(sandbox.root.path) ZDOTDIR=\(sandbox.root.path)
        ForceCommand cd '\(sandbox.root.path)' && echo ready && exec /bin/sh -f
        """
        let file = sandbox.path("sshd_config")
        try Data(config.utf8).write(to: URL(fileURLWithPath: file))
        return try ChildProcess(executable: URL(fileURLWithPath: "/usr/sbin/sshd"), arguments: ["-D", "-f", file],
                                environment: ["PATH": "/usr/bin:/bin"], currentDirectory: sandbox.root)
    }

    @Test func authenticationFailureAndCancellationAreLocalToOneAttempt() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let client = try await sandbox.makeKey("client", passphrase: "test-only")
        let host = try await sandbox.makeKey("host")
        let port = Int.random(in: 42000..<60000)
        let server = try startServer(sandbox, port: port, hostKey: host)
        try await Task.sleep(for: .milliseconds(400))
        let answers = Answers()
        let session = makeSession(sandbox, port: port, user: NSUserName(), authentication: .key(path: client), answers: answers)
        var seen: [SSHSession.State] = []
        session.onStateChange = { seen.append($0) }
        answers.typed = "incorrect"
        await session.connect()
        #expect(await wait { session.state == .ended(code: 255) })
        #expect(seen.contains(.connecting) && seen.contains(.verifyingHost) && seen.contains(.authenticating))
        #expect(!session.cancelled && !session.isActive && !session.terminal.text.contains("incorrect"))
        answers.typed = nil
        await session.connect()
        #expect(await wait { session.state == .ended(code: 255) })
        #expect(session.cancelled && session.summary == "已取消连接")
        answers.typed = "test-only"
        await session.connect()
        #expect(await wait { session.terminal.text.contains("ready") && session.state == .running })
        #expect(!session.cancelled && !session.terminal.text.contains("test-only"))
        // 模拟服务端异常结束会话，保留输出与退出码，等待用户重连。
        session.terminal.send("exit 42\n")
        #expect(await wait { session.state == .ended(code: 42) })
        #expect(!session.isActive && !session.cancelled && session.summary == "已断开")
        #expect(session.terminal.text.contains("ready"))
        await session.close()
        await server.shutdown(grace: .zero)
    }

    @Test func verifiesHostOnceThenBlocksChangedKey() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let client = try await sandbox.makeKey("client")
        let firstKey = try await sandbox.makeKey("host1"), secondKey = try await sandbox.makeKey("host2")
        let port = Int.random(in: 42000..<60000)
        var server = try startServer(sandbox, port: port, hostKey: firstKey)
        try await Task.sleep(for: .milliseconds(400))

        // 拒绝核对时不得建立连接，也不写入 known_hosts。
        let refused = Answers()
        refused.trustHost = false
        let first = makeSession(sandbox, port: port, user: NSUserName(), authentication: .key(path: client), answers: refused)
        await first.connect()
        #expect(await wait { first.state == .ended(code: 255) })
        #expect(!FileManager.default.fileExists(atPath: sandbox.path("known_hosts")))

        let answers = Answers()
        let session = makeSession(sandbox, port: port, user: NSUserName(), authentication: .key(path: client), answers: answers)
        await session.connect()
        #expect(await wait { session.state == .running && answers.questions.count == 1 })
        guard case let .verifyHost(prompt)? = answers.questions.first else { Issue.record("no host prompt"); return }
        #expect(prompt.keyType == "ED25519" && prompt.fingerprint.hasPrefix("SHA256:"))
        session.terminal.send("echo mark-$((40+2))\n")
        #expect(await wait { session.terminal.text.contains("mark-42") })

        // 同一面板断开后重连，不再询问，也不重放命令。
        await session.close()
        #expect(!session.isActive)
        await session.connect()
        #expect(await wait { session.state == .running })
        session.terminal.send("echo again-$((1+1))\n")
        #expect(await wait { session.terminal.text.contains("again-2") })
        #expect(answers.questions.count == 1)
        await session.close()
        await server.shutdown(grace: .zero)

        server = try startServer(sandbox, port: port, hostKey: secondKey)
        try await Task.sleep(for: .milliseconds(400))
        let changed = makeSession(sandbox, port: port, user: NSUserName(), authentication: .key(path: client), answers: answers)
        await changed.connect()
        #expect(await wait { changed.state == .ended(code: 255) })
        #expect(changed.terminal.text.contains("REMOTE HOST IDENTIFICATION HAS CHANGED"))
        #expect(answers.questions.count == 1)
        await server.shutdown(grace: .zero)
    }
}

private let python = ProcessInfo.processInfo.environment["WORKSPACE_SSH_PYTHON"]

/// 密码登录需要带 asyncssh 的 Python：WORKSPACE_SSH_PYTHON=/path/to/python Scripts/test.sh SSHTests
@Suite(.serialized, .enabled(if: python != nil, "未设置 WORKSPACE_SSH_PYTHON")) @MainActor struct PasswordConnections {
    private func startServer(_ sandbox: Sandbox, name: String, password: String) async throws -> (ChildProcess, Int) {
        let key = try await sandbox.makeKey("host-\(name)")
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ssh_password_server.py").path
        let process = try ChildProcess(
            executable: URL(fileURLWithPath: try #require(python)),
            arguments: ["-W", "ignore", script, name, "tester", password, key, sandbox.path("received-\(name)")],
            environment: ["PATH": "/usr/bin:/bin", "HOME": sandbox.root.path], currentDirectory: sandbox.root)
        for await line in process.lines {
            if let port = Int(String(decoding: line, as: UTF8.self)) { return (process, port) }
        }
        throw ChildProcessError.closed
    }

    private func received(_ sandbox: Sandbox, _ name: String) -> [String] {
        ((try? String(contentsOfFile: sandbox.path("received-\(name)"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    @Test func twoServersConnectWithoutSharingPasswords() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        async let startA = startServer(sandbox, name: "A", password: "pass-a")
        async let startB = startServer(sandbox, name: "B", password: "pass-b")
        let ((serverA, portA), (serverB, portB)) = try await (startA, startB)
        let answers = Answers()
        let a = makeSession(sandbox, port: portA, user: "tester", authentication: .password, password: "pass-a", answers: answers)
        let b = makeSession(sandbox, port: portB, user: "tester", authentication: .password, password: "pass-b", answers: answers)
        async let connectA: Void = a.connect()
        async let connectB: Void = b.connect()
        _ = await (connectA, connectB)
        #expect(await wait { a.terminal.text.contains("A ready") && b.terminal.text.contains("B ready") })
        #expect(received(sandbox, "A") == ["pass-a"] && received(sandbox, "B") == ["pass-b"])
        #expect(!a.terminal.text.contains("pass-a"))

        // 关闭 A 不影响 B。
        await a.close()
        #expect(b.state == .running)
        b.terminal.send("hello\n")
        #expect(await wait { b.terminal.text.contains("B got hello") })

        // 服务端中断后停在已结束状态，由用户重连。
        await serverB.shutdown(grace: .zero)
        #expect(await wait { b.state == .ended(code: 255) })
        await serverA.shutdown(grace: .zero)
    }

    @Test func wrongPasswordIsSentOnceAndCancelStops() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let (server, port) = try await startServer(sandbox, name: "C", password: "right")
        let answers = Answers()
        let wrong = makeSession(sandbox, port: port, user: "tester", authentication: .password, password: "wrong", answers: answers)
        await wrong.connect()
        #expect(await wait { wrong.state == .ended(code: 255) })
        #expect(received(sandbox, "C") == ["wrong"])
        answers.questions = []

        // 未保存密码时询问用户，取消即结束。
        let cancelled = makeSession(sandbox, port: port, user: "tester", authentication: .password, answers: answers)
        await cancelled.connect()
        #expect(await wait { cancelled.state == .ended(code: 255) })
        #expect(answers.questions == [.password(SSHTarget(user: "tester", host: "127.0.0.1", port: port))])
        #expect(received(sandbox, "C") == ["wrong"])

        answers.typed = "right"
        let typed = makeSession(sandbox, port: port, user: "tester", authentication: .password, answers: answers)
        await typed.connect()
        #expect(await wait { typed.terminal.text.contains("C ready") })
        await typed.close()
        await server.shutdown(grace: .zero)
    }
}
