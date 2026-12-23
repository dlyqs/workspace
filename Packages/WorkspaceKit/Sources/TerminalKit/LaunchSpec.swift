import Darwin
import Foundation

/// 终端内启动的程序。参数始终以数组传递，不经过 shell 拼接。
public struct LaunchSpec: Sendable {
    public var executable: String
    public var arguments: [String]
    public var argumentZero: String?
    public var environment: [String: String]
    public var directory: String?

    public init(executable: String, arguments: [String] = [], argumentZero: String? = nil,
                environment: [String: String] = Self.baseEnvironment(), directory: String? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.argumentZero = argumentZero
        self.environment = environment
        self.directory = directory
    }

    /// 当前用户的登录 shell。`-` 前缀使其读取登录配置，补全 Finder 启动时缺少的 PATH。
    public static func loginShell(directory: String?) -> LaunchSpec {
        var shell = "/bin/zsh"
        if let entry = getpwuid(getuid()), let path = entry.pointee.pw_shell {
            let candidate = String(cString: path)
            if access(candidate, X_OK) == 0 { shell = candidate }
        }
        var isDirectory: ObjCBool = false
        let usable = directory.map {
            FileManager.default.fileExists(atPath: $0, isDirectory: &isDirectory) && isDirectory.boolValue
        } ?? false
        return LaunchSpec(executable: shell, argumentZero: "-" + (shell as NSString).lastPathComponent,
                          directory: usable ? directory : NSHomeDirectory())
    }

    public static func baseEnvironment() -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        var result: [String: String] = [
            "TERM": "xterm-256color", "COLORTERM": "truecolor", "TERM_PROGRAM": "Workspace",
            "HOME": NSHomeDirectory(), "USER": NSUserName(), "LOGNAME": NSUserName(),
            "PATH": current["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin",
        ]
        for key in ["SHELL", "TMPDIR", "SSH_AUTH_SOCK", "LANG", "LC_ALL", "LC_CTYPE", "__CF_USER_TEXT_ENCODING"] {
            result[key] = current[key]
        }
        // Finder 启动的应用没有区域设置，缺省时中文会显示为转义字符。
        if result["LANG"] == nil, result["LC_ALL"] == nil, result["LC_CTYPE"] == nil {
            result["LC_CTYPE"] = "UTF-8"
        }
        return result
    }
}
