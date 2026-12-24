import Foundation
@testable import ProviderCursor
import SQLite3
import Testing
@testable import WorkspaceCore

private func parse(_ json: String, weekly: String? = nil) throws -> QuotaSnapshot {
    let shared = try weekly.map { try JSONDecoder().decode(CursorWire.WeeklyUsage.self, from: Data($0.utf8)) }
    return try JSONDecoder().decode(CursorWire.Summary.self, from: Data(json.utf8))
        .snapshot(weekly: shared, sampledAt: Date(timeIntervalSince1970: 1_798_000_000))
}

@Suite struct CursorSummary {
    @Test func monthlyPlanListsBothModelPools() throws {
        let snapshot = try parse("""
        {"billingCycleEnd":"2027-01-05T00:00:00.000Z","membershipType":"pro","individualUsage":{
          "plan":{"used":500,"limit":2000,"totalPercentUsed":25,"autoPercentUsed":10,"apiPercentUsed":40},"onDemand":{"used":0,"limit":1000}}}
        """)
        #expect(snapshot.sharedWindows.map(\.usedPercent) == [25] && snapshot.sharedWindows[0].period == .month)
        #expect(snapshot.windows.compactMap(\.poolName) == ["Cursor 模型", "第三方模型"])
        #expect(snapshot.sharedWindows[0].resetsAt != nil && snapshot.spending?.limit == "USD 10.00")
    }

    @Test func enterpriseMembersUseTheirOwnCapThenTheTeamPool() throws {
        let personal = try parse(#"{"membershipType":"enterprise","individualUsage":{"overall":{"used":7384,"limit":10000}},"teamUsage":{"pooled":{"used":1,"limit":2}}}"#)
        #expect(personal.sharedWindows.count == 1 && abs((personal.sharedWindows[0].usedPercent ?? 0) - 73.84) < 0.001)
        let pooled = try parse(#"{"membershipType":"enterprise","teamUsage":{"pooled":{"used":1,"limit":2}}}"#)
        #expect(pooled.sharedWindows.map(\.usedPercent) == [50] && pooled.windows[0].poolName == "团队共享")
        #expect(throws: AccountFailure.unsupportedAccount) { try parse(#"{"membershipType":"enterprise"}"#) }
    }

    @Test func unifiedPlanUsesTheWeeklyPool() throws {
        let json = #"{"membershipType":"unified_pro","limitType":"user","individualUsage":{"plan":{"totalPercentUsed":0}}}"#
        let current = try parse(json, weekly: #"{"isUnified":true,"usagePercent":42,"nextResetTimestampUtc":"2026-12-28T00:00:00Z"}"#)
        #expect(current.windows.map(\.period) == [.week] && current.windows[0].usedPercent == 42)
        // 周数据已过期时不能当作现状。
        #expect(try parse(json, weekly: #"{"isUnified":true,"usagePercent":42,"nextResetTimestampUtc":"2020-01-01T00:00:00Z"}"#).windows[0].period == .month)
    }
}

@Suite struct CursorAppLogin {
    @Test func encryptedTokenIsReadFromAnIdleDatabase() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-cursor-app \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try AppPaths.createPrivateDirectory(root)
        let file = root.appendingPathComponent("state.vscdb"), password = Data("k".utf8)
        func token(expiresIn seconds: Double) -> String {
            let claims = #"{"sub":"auth0|user_1","exp":\#(Int(Date().timeIntervalSince1970 + seconds))}"#
            return "h.\(Data(claims.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")).s"
        }
        func write(_ token: String) {
            var handle: OpaquePointer?
            sqlite3_open(file.path, &handle)
            let stored = "cursor-safe-storage:v1:" + SafeStorage.encrypt(Data(token.utf8), key: SafeStorage.key(from: password)).base64EncodedString()
            sqlite3_exec(handle, "PRAGMA journal_mode = WAL; CREATE TABLE IF NOT EXISTS ItemTable(key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB);", nil, nil, nil)
            sqlite3_exec(handle, "INSERT INTO ItemTable VALUES('cursorAuth/accessToken', '\(stored)'), ('cursorAuth/cachedEmail', 'A@example.com')", nil, nil, nil)
            // 系统 SQLite 关闭后仍保留附属文件，这里清掉以模拟应用正常退出后的样子。
            sqlite3_exec(handle, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil)
            sqlite3_close(handle)
            for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
        }
        let source = CursorAppSource(database: file, storage: SafeStorage(service: "s", accounts: ["a"], memory: KeyMemory(load: { _ in nil }, save: { _, _ in }, forget: { _ in })) { _, _, _ in (errSecSuccess, password) },
                                     http: AccountHTTP { request in
            #expect(request.url?.host() == "cursor.com")
            #expect(request.value(forHTTPHeaderField: "Cookie")?.hasPrefix("WorkosCursorSessionToken=user_1%3A%3Ah.") == true)
            let body = request.url?.path == "/api/auth/me" ? #"{"email":"a@example.com"}"# : #"{"membershipType":"pro","individualUsage":{"plan":{"totalPercentUsed":7}}}"#
            return (Data(body.utf8), 200)
        })
        #expect(source.login() == nil)
        write(token(expiresIn: 3600))
        #expect(source.login()?.identity == "a@example.com")
        let reading = try await source.read(allowsPrompt: false)
        #expect(reading.userID == "user_1" && reading.email == "a@example.com" && reading.snapshot.windows[0].usedPercent == 7)
        // 只读，不在应用目录中留下附属文件。
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["state.vscdb"])
        let before = source.login()?.revision
        write(token(expiresIn: -10))
        #expect(source.login()?.revision != before)
        await #expect(throws: AccountFailure.waitingForClient) { try await source.read(allowsPrompt: false) }
    }
}
