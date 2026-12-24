import Foundation

/// 应用数据目录。只允许当前用户访问。
public struct AppPaths: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public static var standard: AppPaths {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return AppPaths(root: support.appendingPathComponent("Workspace", isDirectory: true))
    }

    public var layoutFile: URL { root.appendingPathComponent("layout-v2.json") }
    /// 第 1 版布局，只读。
    public var legacyLayoutFile: URL { root.appendingPathComponent("layout.json") }
    public var sshProfilesFile: URL { root.appendingPathComponent("ssh-profiles.json") }
    public var projectsFile: URL { root.appendingPathComponent("projects.json") }
    public var accountsFile: URL { root.appendingPathComponent("accounts.json") }
    public var accountsDatabase: URL { root.appendingPathComponent("accounts.sqlite") }
    /// 官方客户端解包的程序文件，不含账号数据，可随时删除。
    public var grokRuntimeDirectory: URL { root.appendingPathComponent("Runtime/grok", isDirectory: true) }
    public var accountsDirectory: URL { root.appendingPathComponent("Accounts", isDirectory: true) }
    /// 读取本机默认登录时运行官方客户端的空目录，避免读到项目配置。
    public var localProbeDirectory: URL { root.appendingPathComponent("Runtime/probe", isDirectory: true) }

    public static func createPrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // 目录已存在时上面的权限参数不生效。
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}

/// 带版本号的 JSON 文件。写入为原子替换，损坏文件改名保留，不静默覆盖。
public struct JSONFile<Value: Codable & Sendable>: Sendable {
    private struct Envelope: Codable { var version: Int; var value: Value }
    private struct VersionOnly: Decodable { var version: Int }

    public enum LoadResult {
        case missing
        case loaded(Value)
        case quarantined(URL)
    }

    public let url: URL
    public let version: Int

    public init(url: URL, version: Int) { self.url = url; self.version = version }

    public func load() -> LoadResult {
        guard let data = try? Data(contentsOf: url) else { return .missing }
        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.version == version {
            return .loaded(envelope.value)
        }
        let backup = url.deletingPathExtension()
            .appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: url, to: backup)
        return .quarantined(backup)
    }

    public func save(_ value: Value) throws {
        try AppPaths.createPrivateDirectory(url.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(Envelope(version: version, value: value)).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
