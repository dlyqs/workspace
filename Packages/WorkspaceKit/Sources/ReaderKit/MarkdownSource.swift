import cmark_gfm
import cmark_gfm_extensions
import Foundation

public struct MarkdownHeading: Equatable, Sendable {
    public var level: Int
    public var title: String
    /// 与 GitHub 相同的锚点名，重名时依次加 -1、-2。
    public var slug: String
    /// 从 1 开始。
    public var line: Int
}

/// 一份 Markdown 源文本及其目录。行号与源码视图一致。
public struct MarkdownSource: Sendable {
    public let id = UUID()
    public let text: String
    public private(set) var headings: [MarkdownHeading] = []
    /// 文首的 YAML 信息。Markdown 语法不含它，直接解析会变成分隔线和标题。
    let frontMatter: String?
    let frontMatterLines: Int
    /// 交给解析器的内容，行号与 `text` 相同。
    let body: String

    /// 大文件解析目录需数百毫秒，可先跳过，稍后用 `outlined()` 补上。
    public init(_ original: String, hasOutline: Bool = true) {
        // 源码视图只把 LF 当作换行，单独的 CR 不能让行号错开。
        let text = original.utf8.contains(0x0D)
            ? original.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: " ") : original
        self.text = text
        var front: String?, count = 0, body = text
        if text.hasPrefix("---\n") {
            let lines = text.prefix(64 << 10).split(separator: "\n", omittingEmptySubsequences: false)
            if let end = lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }), end > 1, !lines[1].isEmpty {
                front = lines[1..<end].joined(separator: "\n")
                count = end + 1
                body = String(repeating: "\n", count: end) + text[lines[end].endIndex...]
            }
        }
        frontMatter = front
        frontMatterLines = count
        self.body = body
        if hasOutline { headings = CMark.parse(body) { Self.outline($0) } }
    }

    /// 内容与标识不变，只补充目录。
    public func outlined() -> MarkdownSource {
        var result = self
        result.headings = CMark.parse(body) { Self.outline($0) }
        return result
    }

    public func heading(slug: String) -> MarkdownHeading? {
        let wanted = (slug.removingPercentEncoding ?? slug).lowercased()
        return headings.first { $0.slug == wanted }
    }

    private static func outline(_ root: CMark.Node) -> [MarkdownHeading] {
        var headings: [MarkdownHeading] = [], used: [String: Int] = [:]
        CMark.walk(root) { event, node in
            guard event == CMARK_EVENT_ENTER, cmark_node_get_type(node) == CMARK_NODE_HEADING else { return true }
            let title = CMark.plainText(node)
            let base = slug(title), count = used[base, default: 0]
            used[base] = count + 1
            headings.append(MarkdownHeading(level: Int(cmark_node_get_heading_level(node)), title: title,
                                            slug: count == 0 ? base : "\(base)-\(count)", line: Int(cmark_node_get_start_line(node))))
            return true
        }
        return headings
    }

    static func slug(_ title: String) -> String {
        String(String.UnicodeScalarView(title.lowercased().unicodeScalars.compactMap { scalar in
            if scalar == " " { return "-" }
            return scalar == "-" || scalar == "_" || CharacterSet.alphanumerics.contains(scalar) ? scalar : nil
        }))
    }

    /// 在后台定位未改动的正文行。重复内容交给标题和原来的段内偏移处理。
    public func relocatedLine(_ line: Int, from old: MarkdownSource) -> Int {
        let fallback = Int(Self.relocate(Double(line), from: old.headings, to: headings))
        guard line > 1, !Task.isCancelled else { return fallback }
        var rest = old.text.utf8[...]
        for _ in 1..<line {
            guard let lf = rest.firstIndex(of: 10), !Task.isCancelled else { return fallback }
            rest = rest[rest.index(after: lf)...]
        }
        let row = rest.prefix(4097).prefix { $0 != 10 }
        guard !row.isEmpty, row.count <= 4096 else { return fallback }
        let needle = String(decoding: row, as: UTF8.self)
        guard !needle.trimmingCharacters(in: .whitespaces).isEmpty else { return fallback }
        let source = "\n" + text + "\n"
        let pattern = "\n" + needle + "\n"
        guard let range = source.range(of: pattern, options: .literal),
              source.range(of: pattern, options: [.literal, .backwards]) == range, !Task.isCancelled else { return fallback }
        return 1 + source[..<range.lowerBound].utf8.count(where: { $0 == 10 })
    }

    /// 文件在外部修改后，按最近的标题找到原来的阅读位置。
    public static func relocate(_ line: Double, from old: [MarkdownHeading], to new: [MarkdownHeading]) -> Double {
        guard let current = old.lastIndex(where: { Double($0.line) <= line }) else { return line }
        for index in stride(from: current, through: 0, by: -1) {
            let heading = old[index]
            func matches(_ other: MarkdownHeading) -> Bool { other.title == heading.title && other.level == heading.level }
            let ordinal = old[..<index].count(where: matches)
            let candidates = new.indices.filter { matches(new[$0]) }
            guard let found = candidates.dropFirst(ordinal).first ?? candidates.last else { continue }
            guard index == current else { return Double(new[found].line) }
            // 章节变短时不越过下一个标题。
            let moved = Double(new[found].line) + line - Double(heading.line)
            return found + 1 < new.count ? min(moved, Double(new[found + 1].line)) : moved
        }
        return line
    }
}

/// cmark-gfm 的薄封装。只用迭代方式遍历：恶意文件可嵌套上万层，递归会耗尽栈。
enum CMark {
    typealias Node = UnsafeMutablePointer<cmark_node>

    private static let registered: Void = cmark_gfm_core_extensions_ensure_registered()

    static func parse<Result>(_ text: String, _ body: (Node) -> Result) -> Result {
        _ = registered
        let parser = cmark_parser_new(CMARK_OPT_DEFAULT)
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "autolink", "tasklist"] {
            if let found = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, found) }
        }
        var text = text
        text.withUTF8 { bytes in
            bytes.withMemoryRebound(to: CChar.self) { buffer in
                guard let base = buffer.baseAddress else { return }
                let chunk = 64 << 10
                for offset in stride(from: 0, to: buffer.count, by: chunk) {
                    if Task.isCancelled { break }
                    cmark_parser_feed(parser, base + offset, min(chunk, buffer.count - offset))
                }
            }
        }
        let root = cmark_parser_finish(parser)!
        defer { cmark_node_free(root) }
        return body(root)
    }

    /// 回调返回 false 时停止。
    static func walk(_ root: Node, _ body: (cmark_event_type, Node) -> Bool) {
        let iterator = cmark_iter_new(root)
        defer { cmark_iter_free(iterator) }
        while !Task.isCancelled {
            let event = cmark_iter_next(iterator)
            if event == CMARK_EVENT_DONE { return }
            guard let node = cmark_iter_get_node(iterator), body(event, node) else { return }
        }
    }

    static func literal(_ node: Node) -> String { cmark_node_get_literal(node).map { String(cString: $0) } ?? "" }

    static func plainText(_ node: Node) -> String {
        var result = ""
        walk(node) { event, node in
            guard event == CMARK_EVENT_ENTER else { return true }
            switch cmark_node_get_type(node) {
            case CMARK_NODE_TEXT, CMARK_NODE_CODE: result += literal(node)
            case CMARK_NODE_SOFTBREAK, CMARK_NODE_LINEBREAK: result += " "
            default: break
            }
            return true
        }
        return result
    }
}
