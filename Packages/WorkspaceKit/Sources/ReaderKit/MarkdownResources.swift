import Foundation

/// 链接与图片的去向。文件内容不可信，除项目内的本地文件外都要用户确认。
public enum MarkdownTarget: Equatable, Sendable {
    case anchor(String)
    /// `path` 为解析符号链接后的真实路径。
    case file(path: String, anchor: String?, isInside: Bool)
    case web(URL)
    case unsupported
}

public struct MarkdownResources: Equatable, Sendable {
    /// 文档所在目录，相对路径以此为准。
    public var directory: String
    /// 已授权的目录。
    public var root: String
    /// 用户已确认显示的项目外图片。
    public var allowed: Set<String>

    public init(directory: String, root: String, allowed: Set<String> = []) {
        self.directory = directory
        self.root = Self.real(root) ?? root
        self.allowed = allowed
    }

    public func target(_ link: String) -> MarkdownTarget {
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if link.isEmpty { return .unsupported }
        if link.hasPrefix("#") { return .anchor(String(link.dropFirst())) }
        if link.hasPrefix("//") { return URL(string: "https:" + link).map(MarkdownTarget.web) ?? .unsupported }
        if let colon = link.firstIndex(of: ":"), link[..<colon].range(of: "^[A-Za-z][A-Za-z0-9+.-]*$", options: .regularExpression) != nil {
            guard let url = URL(string: link) else { return .unsupported }
            switch url.scheme?.lowercased() {
            case "http", "https": return url.host()?.isEmpty == false ? .web(url) : .unsupported
            case "mailto": return .web(url)
            case "file" where (url.host() ?? "").isEmpty || url.host() == "localhost": return file(url.path, anchor: url.fragment)
            default: return .unsupported
            }
        }
        let parts = link.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let raw = String(parts[0].prefix { $0 != "?" })
        let path = raw.removingPercentEncoding ?? raw
        return file(path.hasPrefix("/") ? path : directory + "/" + path, anchor: parts.count > 1 ? String(parts[1]) : nil)
    }

    private func file(_ path: String, anchor: String?) -> MarkdownTarget {
        // 路径中可能含 NUL，C 接口会在此截断。
        guard !path.contains("\0") else { return .unsupported }
        let path = Self.real(path) ?? (path as NSString).standardizingPath
        return .file(path: path, anchor: anchor, isInside: path == root || path.hasPrefix(root == "/" ? "/" : root + "/"))
    }

    static func real(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}
