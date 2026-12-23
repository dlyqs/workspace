import Foundation

public struct GitDiff: Equatable, Sendable {
    public enum LineKind: Equatable, Sendable { case hunk, context, added, removed, note }

    public struct Line: Equatable, Sendable {
        public var kind: LineKind
        public var old: Int?
        public var new: Int?
        public var text: String

        public init(kind: LineKind, old: Int? = nil, new: Int? = nil, text: String) {
            self.kind = kind
            self.old = old
            self.new = new
            self.text = text
        }
    }

    public var lines: [Line] = []
    public var isBinary = false
    public var isTruncated = false

    public init() {}

    public var added: Int { lines.count { $0.kind == .added } }
    public var removed: Int { lines.count { $0.kind == .removed } }

    /// 解析单个文件的统一格式差异。
    static func parse(_ data: Data, isTruncated: Bool) -> GitDiff {
        var diff = GitDiff()
        diff.isTruncated = isTruncated
        var old = 0, new = 0, remainingOld = 0, remainingNew = 0
        var raw = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        // 末行可能被截断在字符中间。
        if isTruncated || raw.last?.isEmpty == true { raw = raw.dropLast() }
        for bytes in raw {
            // 是否属于差异正文由区块行数决定，正文本身也可能以 @@ 或 --- 开头。
            if remainingOld > 0 || remainingNew > 0 || bytes.first == UInt8(ascii: "\\") {
                let text = String(decoding: bytes.dropFirst(), as: UTF8.self)
                switch bytes.first {
                case UInt8(ascii: "+"):
                    diff.lines.append(Line(kind: .added, new: new, text: text))
                    new += 1; remainingNew -= 1
                case UInt8(ascii: "-"):
                    diff.lines.append(Line(kind: .removed, old: old, text: text))
                    old += 1; remainingOld -= 1
                case UInt8(ascii: "\\"):
                    diff.lines.append(Line(kind: .note, text: "文件末尾没有换行"))
                default:
                    diff.lines.append(Line(kind: .context, old: old, new: new, text: text))
                    old += 1; new += 1; remainingOld -= 1; remainingNew -= 1
                }
                continue
            }
            let line = String(decoding: bytes, as: UTF8.self)
            if line.hasPrefix("@@ "), let ranges = hunk(line) {
                (old, remainingOld, new, remainingNew) = ranges
                diff.lines.append(Line(kind: .hunk, text: line))
            } else if line.hasPrefix("Binary files ") {
                diff.isBinary = true
            } else if line.hasPrefix("old mode ") {
                diff.lines.append(Line(kind: .note, text: "原权限 \(line.dropFirst(9))"))
            } else if line.hasPrefix("new mode ") {
                diff.lines.append(Line(kind: .note, text: "新权限 \(line.dropFirst(9))"))
            }
        }
        diff.markLineEndings()
        return diff
    }

    private static func hunk(_ line: String) -> (Int, Int, Int, Int)? {
        let parts = line.split(separator: " ")
        guard parts.count >= 4 else { return nil }
        func range(_ text: Substring) -> (Int, Int)? {
            let numbers = text.dropFirst().split(separator: ",").map { Int($0) }
            guard let start = numbers.first ?? nil else { return nil }
            return (start, numbers.count > 1 ? numbers[1] ?? 0 : 1)
        }
        guard let old = range(parts[1]), let new = range(parts[2]) else { return nil }
        return (old.0, old.1, new.0, new.1)
    }

    /// 行尾一致时隐藏回车符。只有部分行带回车符时才显示，否则看不出改了什么。
    private mutating func markLineEndings() {
        let content = lines.indices.filter { [.context, .added, .removed].contains(lines[$0].kind) }
        let carriage = content.filter { lines[$0].text.utf8.last == 0x0D }
        for index in carriage {
            var bytes = Array(lines[index].text.utf8.dropLast())
            if carriage.count < content.count { bytes += Array("␍".utf8) }
            lines[index].text = String(decoding: bytes, as: UTF8.self)
        }
    }
}
