import Foundation
import SQLite3
import WorkspaceCore

/// Cursor 桌面应用的登录。令牌由该应用加密保存和续期，本应用只在内存中使用。
/// 接口未公开，字段对照 CodexBar 785de55 的实现与测试样例。
public struct CursorAppSource: LocalAccountSource {
    public let client = LocalClient.cursorApp
    static let host = "https://cursor.com"

    private let database: URL
    private let storage: SafeStorage
    private let http: AccountHTTP

    init(database: URL, storage: SafeStorage, http: AccountHTTP) {
        self.database = database
        self.storage = storage
        self.http = http
    }

    public static func system() -> CursorAppSource {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return CursorAppSource(database: support.appendingPathComponent("Cursor/User/globalStorage/state.vscdb"),
                               storage: SafeStorage(service: "Cursor Safe Storage", accounts: ["Cursor Key", "Cursor"], memory: .keychain), http: .system)
    }

    public func login() -> LocalLogin? {
        let values = stored(["cursorAuth/accessToken", "cursorAuth/cachedEmail"])
        guard let token = values["cursorAuth/accessToken"], !token.isEmpty else { return nil }
        let revision = Self.revision(of: token)
        return LocalLogin(identity: values["cursorAuth/cachedEmail"]?.lowercased() ?? revision, revision: revision)
    }

    public func read(allowsPrompt: Bool) async throws -> AccountReading {
        guard let stored = stored(["cursorAuth/accessToken"]).values.first, !stored.isEmpty else { throw AccountFailure.signedOut }
        let token = try await decrypt(stored, allowsPrompt: allowsPrompt)
        guard let claims = TokenClaims.decode(token), let user = (claims["sub"] as? String)?.split(separator: "|").last.map(String.init),
              user.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }),
              let expiry = claims["exp"] as? Double else { throw AccountFailure.unreadable }
        guard Date(timeIntervalSince1970: expiry) > Date() + 60 else { throw AccountFailure.waitingForClient }

        let headers = ["Cookie": "WorkosCursorSessionToken=\(user)%3A%3A\(token)", "Origin": Self.host]
        func fetch(_ path: String, body: Data? = nil) async throws -> Data {
            try await http.json(URL(string: Self.host + path)!, headers: headers, body: body)
        }
        async let profileData = fetch("/api/auth/me")
        let summaryData = try await fetch("/api/usage-summary")
        guard let summary = try? JSONDecoder().decode(CursorWire.Summary.self, from: summaryData) else { throw AccountFailure.unreadable }
        // 邮箱只用于显示，取不到时不影响额度。
        let email = (try? await profileData).flatMap { try? JSONDecoder().decode(CursorWire.Profile.self, from: $0) }?.email
        // 统一订阅按周共享，套餐接口仍返回旧的月度数据，须另查。
        let weekly = summary.isUnified ? try await fetch("/api/dashboard/get-sand-usage-status", body: Data("{}".utf8)) : nil
        let shared = weekly.flatMap { try? JSONDecoder().decode(CursorWire.WeeklyUsage.self, from: $0) }
        return AccountReading(userID: user, workspaceID: nil, email: email, snapshot: try summary.snapshot(weekly: shared, sampledAt: Date()))
    }

    private func decrypt(_ stored: String, allowsPrompt: Bool) async throws -> String {
        let prefix = "cursor-safe-storage:v1:"
        guard stored.hasPrefix(prefix) else { return stored }
        guard let encrypted = Data(base64Encoded: String(stored.dropFirst(prefix.count))) else { throw AccountFailure.unreadable }
        return String(decoding: try await storage.decrypt(encrypted, allowsPrompt: allowsPrompt), as: UTF8.self)
    }

    /// 以只读方式查询应用的状态库，不在其目录中留下文件。
    private func stored(_ keys: [String]) -> [String: String] {
        guard FileManager.default.fileExists(atPath: database.path) else { return [:] }
        // 应用未运行时库处于 WAL 模式但没有附属文件，普通只读打开会失败。有附属文件时不能这样打开，否则会漏掉新内容。
        let isIdle = !FileManager.default.fileExists(atPath: database.path + "-wal")
        var handle: OpaquePointer?
        defer { sqlite3_close_v2(handle) }
        let address = database.absoluteString + (isIdle ? "?immutable=1" : "")
        guard sqlite3_open_v2(address, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { return [:] }
        sqlite3_busy_timeout(handle, 250)
        var result: [String: String] = [:]
        for key in keys {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(handle, "SELECT CAST(value AS TEXT) FROM ItemTable WHERE key = ?", -1, &statement, nil) == SQLITE_OK,
                  sqlite3_bind_text(statement, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { continue }
            result[key] = String(cString: text)
        }
        return result
    }
}

extension CursorWire {
    struct Profile: Decodable { var email: String? }

    struct WeeklyUsage: Decodable {
        var usagePercent: Double?
        var nextResetTimestampUtc: String?
        var isUnified: Bool?
    }

    /// 金额单位为美分。
    struct Summary: Decodable {
        struct Budget: Decodable { var enabled: Bool?; var used: Double?; var limit: Double? }
        struct Plan: Decodable {
            var used: Double?
            var limit: Double?
            var totalPercentUsed: Double?
            var autoPercentUsed: Double?
            var apiPercentUsed: Double?
        }
        struct Individual: Decodable { var plan: Plan?; var overall: Budget?; var onDemand: Budget? }
        struct Team: Decodable { var pooled: Budget?; var onDemand: Budget? }
        var billingCycleEnd: String?
        var membershipType: String?
        var limitType: String?
        var individualUsage: Individual?
        var teamUsage: Team?

        var isUnified: Bool { membershipType?.lowercased().hasPrefix("unified_") == true && limitType?.lowercased() == "user" }
    }
}

extension CursorWire.Summary {
    func snapshot(weekly: CursorWire.WeeklyUsage?, sampledAt: Date) throws -> QuotaSnapshot {
        let shared = CursorWire.Usage.sharedPool, reset = billingCycleEnd.flatMap(CursorWire.Usage.date)
        var windows: [QuotaWindow] = []
        func add(_ pool: String, _ name: String?, _ percent: Double?) {
            guard let percent, percent.isFinite, percent >= 0 else { return }
            windows.append(QuotaWindow(poolID: pool, poolName: name, period: .month, usedPercent: percent, resetsAt: reset))
        }
        if let weekly, weekly.isUnified == true, let percent = weekly.usagePercent,
           let reset = weekly.nextResetTimestampUtc.flatMap(CursorWire.Usage.date), reset > sampledAt {
            windows.append(QuotaWindow(poolID: shared, poolName: nil, period: .week, usedPercent: percent, resetsAt: reset))
        } else {
            let plan = individualUsage?.plan
            // 企业成员没有个人套餐，依次采用个人上限和团队共享额度。
            let total = plan?.totalPercentUsed ?? Self.percent(plan?.used, plan?.limit)
                ?? Self.percent(individualUsage?.overall?.used, individualUsage?.overall?.limit)
            if let total { add(shared, nil, total) } else {
                add(shared, "团队共享", Self.percent(teamUsage?.pooled?.used, teamUsage?.pooled?.limit))
            }
            add("auto", "Cursor 模型", plan?.autoPercentUsed)
            add("api", "第三方模型", plan?.apiPercentUsed)
        }
        guard !windows.isEmpty else { throw AccountFailure.unsupportedAccount }
        let budget = [individualUsage?.onDemand, teamUsage?.onDemand].compactMap { $0 }.first { ($0.limit ?? 0) > 0 || ($0.used ?? 0) > 0 }
        return QuotaSnapshot(plan: membershipType, windows: windows,
                             sharedPoolID: windows.contains { $0.poolID == shared } ? shared : windows[0].poolID,
                             spending: budget.map {
                                 SpendingLimit(used: $0.used.map(CursorWire.Usage.dollars), limit: $0.limit.map(CursorWire.Usage.dollars),
                                               usedPercent: Self.percent($0.used, $0.limit), resetsAt: reset)
                             }, sampledAt: sampledAt)
    }

    private static func percent(_ used: Double?, _ limit: Double?) -> Double? {
        guard let used, let limit, limit > 0 else { return nil }
        return used / limit * 100
    }
}
