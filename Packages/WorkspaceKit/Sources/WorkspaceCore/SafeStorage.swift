import CommonCrypto
import Foundation
import LocalAuthentication
import Security
import Synchronization

/// 读取 Electron 应用用系统钥匙串加密保存的内容。
/// 用户允许一次后，密钥记入本应用自己的钥匙串条目，之后不再访问对方的条目，也就不再询问。
/// 未获授权时不弹窗，由界面引导用户主动允许。
public final class SafeStorage: Sendable {
    public typealias KeyReader = @Sendable (_ service: String, _ account: String, _ allowsPrompt: Bool) -> (OSStatus, Data?)

    private let service: String
    private let accounts: [String]
    private let readKey: KeyReader
    private let memory: KeyMemory
    private let cached = Mutex<Data?>(nil)

    /// 依次尝试 `accounts` 中的条目，旧版应用可能使用不同名称。
    public init(service: String, accounts: [String], memory: KeyMemory, readKey: @escaping KeyReader = SafeStorage.keychain) {
        self.service = service
        self.accounts = accounts
        self.memory = memory
        self.readKey = readKey
    }

    public func decrypt(_ encrypted: Data, allowsPrompt: Bool) async throws -> Data {
        if let key = cached.withLock({ $0 }), let plain = Self.decrypt(encrypted, key: key) { return plain }
        if let key = await offMain({ [memory, service] in memory.load(service) }) {
            if let plain = Self.decrypt(encrypted, key: key) {
                cached.withLock { $0 = key }
                return plain
            }
            // 对方重装后会更换密钥，记住的已经没用。
            await offMain { [memory, service] in memory.forget(service) }
        }
        var failure = AccountFailure.unreadable
        for account in accounts {
            let (status, password) = await offMain { [service, readKey] in readKey(service, account, allowsPrompt) }
            switch status {
            case errSecSuccess:
                guard let key = password.map(Self.key), let plain = Self.decrypt(encrypted, key: key) else { continue }
                cached.withLock { $0 = key }
                await offMain { [memory, service] in memory.save(service, key) }
                return plain
            case errSecItemNotFound: continue
            // 用户拒绝后同样停在这里，等用户再次主动允许。
            case errSecInteractionNotAllowed, errSecInteractionRequired, errSecAuthFailed, errSecUserCanceled, errSecNoAccessForItem:
                throw AccountFailure.consentRequired
            default: failure = .noResponse
            }
        }
        throw failure
    }

    /// 等待用户回应授权提示时会阻塞线程，不能占用协作线程池。
    private func offMain<Result: Sendable>(_ body: @escaping @Sendable () -> Result) async -> Result {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: body()) }
        }
    }

    public static func keychain(service: String, account: String, allowsPrompt: Bool) -> (OSStatus, Data?) {
        keychain(service: service, account: account, allowsPrompt: allowsPrompt, searching: nil)
    }

    static func keychain(service: String, account: String, allowsPrompt: Bool, searching keychain: AnyObject?) -> (OSStatus, Data?) {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecReturnData: true,
        ]
        if let keychain { query[kSecMatchSearchList] = [keychain] }
        // 提示显示期间占住开关，否则同时进行的后台读取会把提示一并关掉。
        guard !allowsPrompt else { return interaction.withLock { _ in copy(query) } }
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext] = context
        return silently { copy(query) } ?? (errSecNotAvailable, nil)
    }

    /// 保证不弹窗地访问钥匙串。用户正在回应另一个提示时不等待，返回空，由调用方稍后重试。
    static func silently<Result>(_ body: () -> Result) -> Result? {
        // 登录钥匙串属于旧式钥匙串，只认这个进程级开关，查询参数对它不够。
        interaction.withLockIfAvailable { _ in
            _ = setInteractionAllowed?(0)
            defer { _ = setInteractionAllowed?(1) }
            return body()
        }
    }

    private static let interaction = Mutex(())
    /// 该函数已标为弃用但没有替代，动态取得以免编译警告。
    private static let setInteractionAllowed: (@convention(c) (UInt8) -> OSStatus)? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainSetUserInteractionAllowed").map {
            unsafeBitCast($0, to: (@convention(c) (UInt8) -> OSStatus).self)
        }

    private static func copy(_ query: [CFString: Any]) -> (OSStatus, Data?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }

    // MARK: Chromium OSCrypt

    static func key(from password: Data) -> Data {
        let salt = Array("saltysalt".utf8)
        var key = [UInt8](repeating: 0, count: kCCKeySizeAES128)
        _ = password.withUnsafeBytes { password in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password.bindMemory(to: CChar.self).baseAddress, password.count,
                                 salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, key.count)
        }
        return Data(key)
    }

    static func decrypt(_ encrypted: Data, key: Data) -> Data? {
        guard encrypted.starts(with: Data("v10".utf8)) else { return nil }
        // 密钥不对时系统接口也会返回成功，须自行核对填充。保存的内容都是文本，再以编码是否有效排除巧合。
        guard let padded = crypt(CCOperation(kCCDecrypt), Data(encrypted.dropFirst(3)), key: key, padding: false),
              let count = padded.last.map(Int.init), (1...kCCBlockSizeAES128).contains(count), count <= padded.count,
              padded.suffix(count).allSatisfy({ $0 == UInt8(count) }) else { return nil }
        let plain = Data(padded.dropLast(count))
        return String(validating: plain, as: UTF8.self) == nil ? nil : plain
    }

    static func encrypt(_ plain: Data, key: Data) -> Data {
        Data("v10".utf8) + (crypt(CCOperation(kCCEncrypt), plain, key: key) ?? Data())
    }

    private static func crypt(_ operation: CCOperation, _ input: Data, key: Data, padding: Bool = true) -> Data? {
        let vector = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        let input = Array(input), key = Array(key)
        var output = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128), length = 0
        let status = CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(padding ? kCCOptionPKCS7Padding : 0), key, key.count, vector,
                             input, input.count, &output, output.count, &length)
        return status == kCCSuccess ? Data(output.prefix(length)) : nil
    }
}

/// 记住用户已允许读取的密钥。
public struct KeyMemory: Sendable {
    public var load: @Sendable (_ service: String) -> Data?
    public var save: @Sendable (_ service: String, _ key: Data) -> Void
    public var forget: @Sendable (_ service: String) -> Void

    public init(load: @escaping @Sendable (String) -> Data?, save: @escaping @Sendable (String, Data) -> Void,
                forget: @escaping @Sendable (String) -> Void) {
        self.load = load
        self.save = save
        self.forget = forget
    }

    /// 本应用自己的钥匙串条目，只信任写入它的应用。
    /// 系统按代码签名识别应用：临时签名每次构建都不同，重新构建后读不到，需要用户再允许一次。固定签名则一直有效。
    public static let keychain = KeyMemory(load: { service in
        SafeStorage.keychain(service: item, account: service, allowsPrompt: false).1
    }, save: { service, key in
        SafeStorage.silently {
            delete(service)
            var attributes = query(service)
            attributes[kSecValueData] = key
            attributes[kSecAttrLabel] = "Workspace 读取 \(service)"
            // 保存失败只会在下次启动时再问一次，不影响本次读取。
            _ = SecItemAdd(attributes as CFDictionary, nil)
        }
    }, forget: { service in
        SafeStorage.silently { delete(service) }
    })

    /// 其他签名的旧版本留下的条目，本应用无权删除，交给系统自带的钥匙串工具。不清掉就无法写入新的，每次启动都会再问。
    private static func delete(_ service: String) {
        guard ![errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query(service) as CFDictionary)) else { return }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        tool.arguments = ["delete-generic-password", "-s", item, "-a", service]
        tool.standardOutput = FileHandle.nullDevice
        tool.standardError = FileHandle.nullDevice
        guard (try? tool.run()) != nil else { return }
        tool.waitUntilExit()
    }

    private static let item = "app.workspace.safe-storage"
    private static func query(_ service: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: item, kSecAttrAccount: service]
    }
}

/// 钥匙串条目的修改时间。只读属性，不读取内容，因此不会触发授权。
public func keychainModificationDate(service: String, account: String? = nil) -> Date? {
    var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecReturnAttributes: true]
    if let account { query[kSecAttrAccount] = account }
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
    return (result as? [CFString: Any])?[kSecAttrModificationDate] as? Date
}
