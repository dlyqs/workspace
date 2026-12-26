import Foundation
import WorkspaceCore

public struct SSHProfile: Codable, Equatable, Identifiable, Sendable {
    public enum Authentication: Codable, Equatable, Sendable {
        case password
        case key(path: String)
        case agent
    }

    public let id: UUID
    public var name: String
    /// 主机名、地址，或 `~/.ssh/config` 中的别名。
    public var host: String
    /// 为空时采用 SSH 配置或默认值。
    public var port: Int?
    public var user: String?
    public var authentication: Authentication

    public init(id: UUID = UUID(), name: String, host: String, port: Int? = nil, user: String? = nil,
                authentication: Authentication) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.user = user
        self.authentication = authentication
    }

    /// 旧配置留空别名时会将主机写入名称。列表改用可区分的短编号。
    public var displayName: String {
        name.isEmpty || name == host ? "服务器 · " + id.uuidString.prefix(6) : name
    }

    public enum Problem: Error, Equatable {
        case host, port, user, keyPath
    }

    /// 拒绝会被 ssh 当作选项或破坏提示匹配的输入。
    public func validate() throws {
        guard Self.isPlainToken(host), !host.contains("@"), !host.contains("/") else { throw Problem.host }
        if let port, !(1...65535).contains(port) { throw Problem.port }
        if let user, !Self.isPlainToken(user) { throw Problem.user }
        if case let .key(path) = authentication {
            var isDirectory: ObjCBool = false
            let expanded = (path as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/"), FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { throw Problem.keyPath }
        }
    }

    private static func isPlainToken(_ text: String) -> Bool {
        !text.isEmpty && !text.hasPrefix("-") && text.unicodeScalars.allSatisfy {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
        }
    }
}

/// 经 `ssh -G` 展开配置后的实际目标。密码只绑定到它，而不是用户填写的别名。
public struct SSHTarget: Equatable, Sendable {
    public var user: String
    public var host: String
    public var port: Int
    /// ssh 在密码提示中显示的主机名。
    public var promptHost: String

    public init(user: String, host: String, port: Int, promptHost: String? = nil) {
        self.user = user
        self.host = host
        self.port = port
        self.promptHost = promptHost ?? host
    }

    public var description: String { "\(user)@\(host):\(port)" }
}

public enum SSHCommandError: Error, Equatable { case configuration }

public struct SSHCommand: Sendable {
    public static let executable = "/usr/bin/ssh"
    /// 测试用于指向隔离的配置与 known_hosts。
    public var extraArguments: [String]

    public init(extraArguments: [String] = []) { self.extraArguments = extraArguments }

    public func arguments(for profile: SSHProfile) throws -> [String] {
        try profile.validate()
        // 命令行选项优先于用户配置，以下安全设置不会被 ~/.ssh/config 放宽。
        var result = extraArguments + [
            "-o", "StrictHostKeyChecking=ask",
            "-o", "VerifyHostKeyDNS=no",
            "-o", "NoHostAuthenticationForLocalhost=no",
            // 复用连接会让关闭一个面板影响另一个。
            "-o", "ControlMaster=no",
            "-o", "ControlPath=none",
            "-o", "NumberOfPasswordPrompts=1",
            "-o", "ConnectTimeout=15",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
        ]
        switch profile.authentication {
        case .password:
            result += ["-o", "PubkeyAuthentication=no",
                       "-o", "PreferredAuthentications=password,keyboard-interactive"]
        case let .key(path):
            result += ["-o", "IdentitiesOnly=yes", "-i", (path as NSString).expandingTildeInPath]
        case .agent:
            break
        }
        if let port = profile.port { result += ["-p", String(port)] }
        if let user = profile.user { result += ["-l", user] }
        return result + ["--", profile.host]
    }

    public func resolve(_ profile: SSHProfile) async throws -> SSHTarget {
        let process = try ChildProcess(
            executable: URL(fileURLWithPath: Self.executable),
            arguments: ["-G"] + arguments(for: profile),
            environment: ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "USER": NSUserName()],
            currentDirectory: URL(fileURLWithPath: "/"))
        // 配置中的 Match exec 可能卡住。
        let timeout = Task {
            try await Task.sleep(for: .seconds(10))
            await process.shutdown(grace: .zero)
        }
        defer { timeout.cancel() }
        process.closeInput()
        var values: [String: String] = [:]
        for await line in process.lines {
            let parts = String(decoding: line, as: UTF8.self).split(separator: " ", maxSplits: 1)
            if parts.count == 2, values[String(parts[0])] == nil { values[String(parts[0])] = String(parts[1]) }
        }
        guard await process.waitForExit() == 0, let user = values["user"], let host = values["hostname"],
              let port = values["port"].flatMap(Int.init) else { throw SSHCommandError.configuration }
        return SSHTarget(user: user, host: host, port: port, promptHost: values["hostkeyalias"])
    }
}

/// 连接配置文件。不含密码。
public struct SSHProfileStore: Sendable {
    private let file: JSONFile<[SSHProfile]>
    public init(paths: AppPaths) { file = JSONFile(url: paths.sshProfilesFile, version: 1) }

    public func load() -> [SSHProfile] {
        if case let .loaded(profiles) = file.load() { profiles } else { [] }
    }
    public func save(_ profiles: [SSHProfile]) throws { try file.save(profiles) }
}
