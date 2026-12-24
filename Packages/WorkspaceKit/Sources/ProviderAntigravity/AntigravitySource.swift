import Foundation
import WorkspaceCore

/// Antigravity 桌面应用的额度，含 Gemini 与第三方模型。
/// 服务条款禁止第三方软件直接使用其登录令牌，只允许通过官方命令行等受支持的接口，因此这里从不读取令牌。
/// 命令行与桌面应用共用钥匙串中的同一份登录。`usage` 不发送模型请求。
public struct AntigravitySource: LocalAccountSource {
    public typealias Launcher = @Sendable (_ executable: URL, _ arguments: [String]) throws -> ChildProcess

    public let client = LocalClient.antigravity
    /// 更早的版本没有 `usage` 子命令，可能把它当作提示词，不能直接调用。
    static let minimumVersion = "1.5.22"

    private let storage: URL
    private let candidates: @Sendable () -> [URL]
    private let signedInSince: @Sendable () -> Date?
    private let launch: Launcher
    private let timeout: Duration

    /// `storage` 是桌面应用的状态文件，只用其中的邮箱发现换号。
    init(storage: URL, candidates: @escaping @Sendable () -> [URL], signedInSince: @escaping @Sendable () -> Date?,
         timeout: Duration = .seconds(60), launch: @escaping Launcher) {
        self.storage = storage
        self.candidates = candidates
        self.signedInSince = signedInSince
        self.launch = launch
        self.timeout = timeout
    }

    public static func system(workDirectory: URL, resolver: ExecutableResolver = ExecutableResolver()) -> AntigravitySource {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return AntigravitySource(
            storage: home.appendingPathComponent("Library/Application Support/antigravity/app_storage.json"),
            candidates: { [resolver.resolve("agy")].compactMap { $0 } + bundledWithJetBrains(home) },
            signedInSince: { keychainModificationDate(service: "gemini", account: "antigravity") },
            launch: { executable, arguments in
                try AppPaths.createPrivateDirectory(workDirectory)
                return try ChildProcess(executable: executable, arguments: arguments, environment: environment(searchPath: resolver.searchPath),
                                        currentDirectory: workDirectory)
            })
    }

    /// JetBrains 的 IDE 会自行下载并更新同一个官方命令行，未单独安装或版本过旧时可用它。新版本在前。
    static func bundledWithJetBrains(_ home: URL) -> [URL] {
        let root = home.appendingPathComponent("Library/Caches/JetBrains")
        func children(_ url: URL) -> [URL] { (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] }
        return children(root).flatMap { children($0.appendingPathComponent("acp-agents/antigravity-acp")) }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
            .compactMap { ExecutableResolver(directories: [$0.path]).resolve("antigravity") }
    }

    static func environment(searchPath: String) -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        var result = ["HOME": NSHomeDirectory(), "PATH": searchPath, "AGY_CLI_DISABLE_AUTO_UPDATE": "true"]
        for key in ["USER", "LOGNAME", "TMPDIR", "LANG", "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY",
                    "https_proxy", "http_proxy", "all_proxy", "no_proxy", "SSL_CERT_FILE"] {
            result[key] = current[key]
        }
        return result
    }

    public func login() -> LocalLogin? {
        struct Storage: Decodable {
            var user: String?
            enum CodingKeys: String, CodingKey { case user = "agy.onboarding.lastLoginUsername" }
        }
        guard let changed = signedInSince() else { return nil }
        let user = (try? Data(contentsOf: storage)).flatMap { try? JSONDecoder().decode(Storage.self, from: $0) }?.user
        return LocalLogin(identity: user?.lowercased() ?? "cli", revision: String(changed.timeIntervalSince1970))
    }

    public func read(allowsPrompt: Bool) async throws -> AccountReading {
        let executable = try await supportedExecutable()
        // 未登录时 `usage` 可能打开浏览器，先确认登录状态。
        let status = try await run(executable, ["login", "--status"])
        guard status.status == 0 else { throw AccountFailure.signedOut }
        // 使用 API 密钥或云项目时没有个人额度，也不会显示邮箱。
        guard let email = String(decoding: status.output, as: UTF8.self).split(whereSeparator: \.isWhitespace)
            .first(where: { $0.contains("@") })?.lowercased() else { throw AccountFailure.unsupportedAccount }
        let output = try await run(executable, ["usage", "--json"]).output
        guard !output.isEmpty else { throw AccountFailure.noResponse }
        guard let report = try? JSONDecoder().decode(AntigravityReport.self, from: output) else { throw AccountFailure.unreadable }
        return AccountReading(userID: email, workspaceID: nil, email: email, snapshot: try report.snapshot(sampledAt: Date()))
    }

    public func failure(for error: any Error) -> AccountFailure {
        if let failure = error as? AccountFailure { return failure }
        return error is ChildProcessError || error is DeadlineExceeded ? .noResponse : .unreadable
    }

    private func supportedExecutable() async throws -> URL {
        let candidates = candidates()
        for candidate in candidates {
            guard let output = try? await run(candidate, ["--version"]).output else { continue }
            let version = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard version.first?.isNumber == true else { continue }
            if version.compare(Self.minimumVersion, options: .numeric) != .orderedAscending { return candidate }
        }
        throw candidates.isEmpty ? AccountFailure.clientNotFound : .clientOutdated
    }

    private func run(_ executable: URL, _ arguments: [String]) async throws -> (status: Int32, output: Data) {
        let process = try launch(executable, arguments)
        process.closeInput()
        return try await process.collect(within: timeout)
    }
}

/// `usage --json` 的输出，对照 1.6.2 的真实结果。字段未见于官方文档，升级后须重跑测试。
struct AntigravityReport: Decodable {
    struct Command: Decodable { var name: String; var data: Payload }
    struct Payload: Decodable { var groups: [Group]? }
    struct Group: Decodable { var name: String?; var description: String?; var buckets: [Bucket]? }
    struct Bucket: Decodable {
        var id: String
        var window: String?
        var remaining_fraction: Double?
        var reset_time: String?
        var disabled: Bool?
    }
    var status: String
    var command: Command?

    func snapshot(sampledAt: Date) throws -> QuotaSnapshot {
        guard status == "SUCCESS", let command, command.name == "usage" else { throw AccountFailure.unreadable }
        let windows = (command.data.groups ?? []).flatMap { group -> [QuotaWindow] in
            let buckets = (group.buckets ?? []).filter { $0.disabled != true }
            guard let first = buckets.first else { return [] }
            let pool = first.id.split(separator: "-").first.map(String.init) ?? first.id
            let items = buckets.map { Self.window($0, pool: pool, name: Self.name(group, pool: pool), sampledAt: sampledAt) }
            // 与其他服务一致，短周期在前。
            return items.filter { $0.period == .fiveHours } + items.filter { $0.period != .fiveHours }
        }
        guard windows.contains(where: { $0.usedPercent != nil }) else { throw AccountFailure.unreadable }
        let shared = windows.contains { $0.poolID == "gemini" } ? "gemini" : windows[0].poolID
        return QuotaSnapshot(plan: nil, windows: windows, sharedPoolID: shared, sampledAt: sampledAt)
    }

    private static func window(_ bucket: Bucket, pool: String, name: String, sampledAt: Date) -> QuotaWindow {
        let (period, length): (QuotaWindow.Period, TimeInterval?) = switch bucket.window {
        case "5h": (.fiveHours, 5 * 3600)
        case "weekly": (.week, 7 * 86400)
        default: (.unknown, nil)
        }
        let used = bucket.remaining_fraction.flatMap { $0.isFinite ? min(max(1 - $0, 0), 1) * 100 : nil }
        var reset = bucket.reset_time.flatMap { try? Date($0.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression), strategy: .iso8601) }
        // 尚未使用的周期没有开始计时，服务给出的是“此刻加一个周期”，每次查询都会变。
        if used == 0, let length, let date = reset, abs(date.timeIntervalSince(sampledAt) - length) < 300 { reset = nil }
        return QuotaWindow(poolID: pool, poolName: name, period: period, usedPercent: used, resetsAt: reset)
    }

    /// 组名可能与实际包含的模型不符，以说明中列出的模型为准。
    private static func name(_ group: Group, pool: String) -> String {
        if pool == "gemini" { return "Gemini 模型" }
        let families = ["Claude", "GPT"].filter { group.description?.contains($0) == true }
        return families.isEmpty ? group.name ?? pool : families.joined(separator: " 与 ") + " 模型"
    }
}
