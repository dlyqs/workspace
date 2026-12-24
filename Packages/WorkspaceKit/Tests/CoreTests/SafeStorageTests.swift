import Foundation
import Security
import Testing
@testable import WorkspaceCore

@Suite struct SafeStorageTests {
    /// 固定样例，由 Chromium 相同参数的独立实现（openssl）生成。
    @Test func decryptsTheChromiumFormat() throws {
        let encrypted = try #require(Data(base64Encoded: "djEwYaEyF4kajVgCcyjPqYQOtQ=="))
        let key = SafeStorage.key(from: Data("peanuts".utf8))
        #expect(SafeStorage.decrypt(encrypted, key: key).map { String(decoding: $0, as: UTF8.self) } == "hello 你好")
        #expect(SafeStorage.decrypt(Data("plain".utf8), key: key) == nil)
        // 密钥不对必须能识别出来，不能返回乱码。
        #expect((0..<500).allSatisfy { SafeStorage.decrypt(encrypted, key: SafeStorage.key(from: Data("wrong\($0)".utf8))) == nil })
    }

    /// 模拟钥匙串：记录读取对方条目的次数，以及本应用记住的密钥。
    private final class Keychain: @unchecked Sendable {
        private let lock = NSLock()
        private var remembered: [String: Data] = [:]
        private var reads: [Bool] = []
        var password = Data("p".utf8)
        var prompts: [Bool] { lock.withLock { reads } }
        var remembersKey: Bool { lock.withLock { !remembered.isEmpty } }

        /// 每次调用相当于重新启动一次应用。对方的条目始终要求用户允许。
        func launch() -> SafeStorage {
            SafeStorage(service: "s", accounts: ["a"], memory: KeyMemory(
                load: { service in self.lock.withLock { self.remembered[service] } },
                save: { service, key in self.lock.withLock { self.remembered[service] = key } },
                forget: { service in self.lock.withLock { self.remembered[service] = nil } })
            ) { _, _, allowsPrompt in
                self.lock.withLock { self.reads.append(allowsPrompt) }
                return allowsPrompt ? (errSecSuccess, self.password) : (errSecInteractionNotAllowed, nil)
            }
        }
    }

    @Test func allowingOnceLastsAcrossLaunches() async throws {
        let keychain = Keychain(), plain = Data("x".utf8)
        let encrypted = SafeStorage.encrypt(plain, key: SafeStorage.key(from: keychain.password))
        await #expect(throws: AccountFailure.consentRequired) { try await keychain.launch().decrypt(encrypted, allowsPrompt: false) }
        let storage = keychain.launch()
        for allows in [true, true, false] { #expect(try await storage.decrypt(encrypted, allowsPrompt: allows) == plain) }
        for _ in 0..<3 { #expect(try await keychain.launch().decrypt(encrypted, allowsPrompt: false) == plain) }
        #expect(keychain.prompts == [false, true])
    }

    @Test func replacedKeyIsForgottenAndAskedForAgain() async throws {
        let keychain = Keychain()
        _ = try await keychain.launch().decrypt(SafeStorage.encrypt(Data("x".utf8), key: SafeStorage.key(from: keychain.password)), allowsPrompt: true)
        keychain.password = Data("new".utf8)
        let encrypted = SafeStorage.encrypt(Data("y".utf8), key: SafeStorage.key(from: keychain.password))
        await #expect(throws: AccountFailure.consentRequired) { try await keychain.launch().decrypt(encrypted, allowsPrompt: false) }
        #expect(!keychain.remembersKey)
        #expect(try await keychain.launch().decrypt(encrypted, allowsPrompt: true) == Data("y".utf8))
        #expect(try await keychain.launch().decrypt(encrypted, allowsPrompt: false) == Data("y".utf8))
    }

    @Test func denialAsksForConsent() async throws {
        let encrypted = SafeStorage.encrypt(Data("x".utf8), key: SafeStorage.key(from: Data("p".utf8)))
        for status in [errSecInteractionNotAllowed, errSecUserCanceled, errSecAuthFailed] {
            let denied = SafeStorage(service: "s", accounts: ["a"], memory: KeyMemory(load: { _ in nil }, save: { _, _ in }, forget: { _ in })) { _, _, _ in (status, nil) }
            await #expect(throws: AccountFailure.consentRequired) { try await denied.decrypt(encrypted, allowsPrompt: true) }
        }
    }

    /// 后台读取其他应用的条目时不得弹窗。在临时钥匙串中放一个不信任任何程序的条目实测。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKSPACE_TEST_KEYCHAIN"] == "1"))
    func backgroundReadNeverPrompts() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-\(UUID().uuidString).keychain-db").path
        func security(_ arguments: String...) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
            process.arguments = arguments
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
        }
        try security("create-keychain", "-p", "test", path)
        defer { try? security("delete-keychain", path) }
        try security("unlock-keychain", "-p", "test", path)
        try security("add-generic-password", "-s", "workspace-test", "-a", "a", "-w", "secret", "-T", "", path)
        let keychain = try #require(open(path))
        let started = ContinuousClock.now
        let (status, data) = SafeStorage.keychain(service: "workspace-test", account: "a", allowsPrompt: false, searching: keychain)
        #expect(data == nil && [errSecInteractionNotAllowed, errSecAuthFailed].contains(status), "状态 \(status)")
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    /// 只有旧接口能打开指定文件，动态取得以免弃用警告。
    private func open(_ path: String) -> AnyObject? {
        typealias Open = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<Unmanaged<AnyObject>?>) -> OSStatus
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainOpen") else { return nil }
        var result: Unmanaged<AnyObject>?
        return unsafeBitCast(symbol, to: Open.self)(path, &result) == errSecSuccess ? result?.takeRetainedValue() : nil
    }
}
