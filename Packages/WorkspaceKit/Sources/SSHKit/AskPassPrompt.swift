import Foundation

public struct HostKeyPrompt: Equatable, Sendable {
    public var host: String
    public var keyType: String
    public var fingerprint: String
}

/// ssh 交给应答程序的提示。只有完全符合客户端自身格式的密码提示才可自动填充。
public enum AskPassPrompt: Equatable, Sendable {
    case hostKey(HostKeyPrompt)
    case password
    case keyPassphrase(path: String)
    /// 二次验证、跳板机密码及其他内容，交由用户处理。
    case other(String)

    public static func classify(_ text: String, target: SSHTarget) -> AskPassPrompt {
        if text == "\(target.user.prefix(30))@\(target.promptHost.prefix(128))'s password: " { return .password }
        if text.hasPrefix("The authenticity of host '"), let prompt = hostKey(text) { return .hostKey(prompt) }
        let passphrase = "Enter passphrase for key '"
        if text.hasPrefix(passphrase), text.hasSuffix("': ") {
            return .keyPassphrase(path: String(text.dropFirst(passphrase.count).dropLast(3)))
        }
        return .other(text)
    }

    private static func hostKey(_ text: String) -> HostKeyPrompt? {
        guard text.contains("(yes/no/[fingerprint])? "),
              let host = text.firstMatch(of: /^The authenticity of host '(.+?)' can't be established\./),
              let key = text.firstMatch(of: /\n(\S+) key fingerprint is:? ?(SHA256:[A-Za-z0-9+\/]{43})\.?\n/) else { return nil }
        return HostKeyPrompt(host: String(host.1), keyType: String(key.1), fingerprint: String(key.2))
    }
}
