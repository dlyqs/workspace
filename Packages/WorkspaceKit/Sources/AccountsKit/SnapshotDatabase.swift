import Foundation
import SQLite3
import WorkspaceCore

public struct QuotaSample: Equatable, Sendable, Identifiable {
    public var windowID: String
    public var sampledAt: Date
    public var usedPercent: Double?
    public var resetsAt: Date?
    public var id: String { "\(windowID)@\(sampledAt.timeIntervalSince1970)" }
}

struct DatabaseError: Error { var code: Int32 }

/// 额度快照与变化记录。只由 `AccountStore` 在自身隔离域内访问。
/// 每行带身份摘要，账号重新绑定后不会读到旧身份的数据。
final class SnapshotDatabase {
    static let retention: TimeInterval = 90 * 86400
    private static let schemaVersion: Int32 = 1
    private var handle: OpaquePointer?

    init(url: URL) throws {
        try AppPaths.createPrivateDirectory(url.deletingLastPathComponent())
        do { try open(url) } catch {
            // 只有文件本身损坏或版本不符才改名保留。被占用或磁盘写满时原文件必须留在原处。
            guard let code = (error as? DatabaseError)?.code, [SQLITE_NOTADB, SQLITE_CORRUPT, SQLITE_MISMATCH].contains(code)
            else { throw error }
            let backup = url.deletingPathExtension()
                .appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).sqlite")
            try FileManager.default.moveItem(at: url, to: backup)
            try open(url)
        }
    }

    deinit { sqlite3_close_v2(handle) }

    private func open(_ url: URL) throws {
        sqlite3_close_v2(handle)
        handle = nil
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else { throw failure }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        sqlite3_busy_timeout(handle, 1000)
        // 删除账号后不在空闲页中留下内容。
        try execute("PRAGMA secure_delete = ON")
        var version: Int32 = 0
        try run("PRAGMA user_version") { version = sqlite3_column_int($0, 0) }
        guard version == 0 || version == Self.schemaVersion else { throw DatabaseError(code: SQLITE_MISMATCH) }
        guard version == 0 else { return }
        try transaction {
            try execute("""
            CREATE TABLE snapshot(account TEXT PRIMARY KEY, digest TEXT NOT NULL, sampled_at REAL NOT NULL, payload BLOB NOT NULL)
            """)
            try execute("""
            CREATE TABLE sample(account TEXT NOT NULL, window TEXT NOT NULL, sampled_at REAL NOT NULL,
                                used REAL, resets_at REAL, PRIMARY KEY(account, window, sampled_at)) WITHOUT ROWID
            """)
            try execute("PRAGMA user_version = \(Self.schemaVersion)")
        }
    }

    func snapshot(account: UUID, digest: String) throws -> QuotaSnapshot? {
        var payload: Data?
        try run("SELECT payload FROM snapshot WHERE account = ? AND digest = ?", [.text(account.uuidString), .text(digest)]) {
            payload = Self.blob($0, 0)
        }
        return payload.flatMap { try? JSONDecoder().decode(QuotaSnapshot.self, from: $0) }
    }

    /// 保存最新快照，并只为发生变化的周期追加记录。早于已存数据的结果会被忽略。
    func save(_ snapshot: QuotaSnapshot, account: UUID, digest: String) throws {
        let payload = try JSONEncoder().encode(snapshot)
        let time = snapshot.sampledAt.timeIntervalSince1970
        try transaction {
            var existing: (digest: String, time: Double)?
            try run("SELECT digest, sampled_at FROM snapshot WHERE account = ?", [.text(account.uuidString)]) {
                existing = (Self.text($0, 0), sqlite3_column_double($0, 1))
            }
            if let existing, existing.digest == digest, existing.time > time { return }
            if let existing, existing.digest != digest {
                try run("DELETE FROM sample WHERE account = ?", [.text(account.uuidString)])
            }
            try run("INSERT OR REPLACE INTO snapshot VALUES(?, ?, ?, ?)",
                    [.text(account.uuidString), .text(digest), .real(time), .blob(payload)])
            for window in snapshot.windows {
                var last: QuotaSample?
                try run("""
                SELECT sampled_at, used, resets_at FROM sample WHERE account = ? AND window = ? ORDER BY sampled_at DESC LIMIT 1
                """, [.text(account.uuidString), .text(window.id)]) { last = Self.sample($0, window: window.id) }
                if let last, last.usedPercent == window.usedPercent, Self.sameMinute(last.resetsAt, window.resetsAt) { continue }
                try run("INSERT OR REPLACE INTO sample VALUES(?, ?, ?, ?, ?)", [
                    .text(account.uuidString), .text(window.id), .real(time), .optional(window.usedPercent),
                    .optional(window.resetsAt?.timeIntervalSince1970),
                ])
            }
            try run("DELETE FROM sample WHERE sampled_at < ?", [.real(time - Self.retention)])
        }
    }

    func history(account: UUID) throws -> [QuotaSample] {
        var result: [QuotaSample] = []
        try run("SELECT sampled_at, used, resets_at, window FROM sample WHERE account = ? ORDER BY sampled_at",
                [.text(account.uuidString)]) { result.append(Self.sample($0, window: Self.text($0, 3))) }
        return result
    }

    func clearHistory(account: UUID) throws {
        try run("DELETE FROM sample WHERE account = ?", [.text(account.uuidString)])
    }

    func delete(account: UUID) throws {
        try transaction {
            try clearHistory(account: account)
            try run("DELETE FROM snapshot WHERE account = ?", [.text(account.uuidString)])
        }
    }

    // MARK: SQLite

    private enum Value { case text(String), real(Double), blob(Data), null
        static func optional(_ value: Double?) -> Value { value.map(Value.real) ?? .null }
    }

    private var failure: DatabaseError { DatabaseError(code: sqlite3_errcode(handle)) }

    private func execute(_ sql: String) throws { try run(sql) }

    private func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do { try body(); try execute("COMMIT") } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func run(_ sql: String, _ values: [Value] = [], row: (OpaquePointer) -> Void = { _ in }) throws {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared else { throw failure }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let code = switch value {
            case let .text(text): sqlite3_bind_text(statement, position, text, -1, transient)
            case let .real(number): sqlite3_bind_double(statement, position, number)
            case let .blob(data): data.withUnsafeBytes {
                sqlite3_bind_blob(statement, position, $0.baseAddress, Int32(data.count), transient) }
            case .null: sqlite3_bind_null(statement, position)
            }
            guard code == SQLITE_OK else { throw failure }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row(statement)
            case SQLITE_DONE: return
            default: throw failure
            }
        }
    }

    private static func text(_ row: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(row, column).map { String(cString: $0) } ?? ""
    }

    private static func blob(_ row: OpaquePointer, _ column: Int32) -> Data? {
        sqlite3_column_blob(row, column).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(row, column))) }
    }

    private static func sample(_ row: OpaquePointer, window: String) -> QuotaSample {
        func number(_ column: Int32) -> Double? {
            sqlite3_column_type(row, column) == SQLITE_NULL ? nil : sqlite3_column_double(row, column)
        }
        return QuotaSample(windowID: window, sampledAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 0)),
                           usedPercent: number(1), resetsAt: number(2).map(Date.init(timeIntervalSince1970:)))
    }

    /// 部分服务每次返回的重置时间有秒级抖动，不算变化。
    private static func sameMinute(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): abs(a.timeIntervalSince(b)) < 60
        default: false
        }
    }
}
