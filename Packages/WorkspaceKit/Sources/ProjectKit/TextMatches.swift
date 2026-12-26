import Foundation
import ReaderKit

/// 位置以源码行和行内 UTF-16 偏移量表示。结果只保留一小段上下文，不保留整份文件。
public struct TextHit: Identifiable, Sendable {
    public struct ID: Hashable, Sendable {
        let path: String
        let line: Int
        let offset: Int
    }

    public let path: String
    public let line: Int
    public let before: String
    public let match: String
    public let after: String
    public let previous: String
    public let next: String
    let offset: Int
    let absoluteOffset: Int
    let identity: ProjectFiles.Identity
    public var id: ID { ID(path: path, line: line, offset: offset) }
    public var label: String { "\(path)，第 \(line) 行，" + before + match + after }

    /// 打开时使用同一次受限读取准备查看器。文件改过时优先匹配原上下文，遇到歧义请用户刷新。
    public func prepare(root: String, query: TextQuery) throws -> FileOpening {
        guard ProjectFiles.valid(path), !ProjectFiles.broad(root), query.includes(path), query.problem == nil else {
            throw FileOpening.Failure(note: "请检查项目与查找范围")
        }
        let absolute = root + "/" + path
        guard let current = ProjectFiles.identity(absolute) else {
            throw FileOpening.Failure(note: "文件已移走或路径含链接，请刷新")
        }
        try Task.checkCancellation()
        guard case let .text(text, truncated) = FileViewerModel.read(absolute, restricted: true) else {
            throw FileOpening.Failure(note: "文件无法读取或已变为二进制，请刷新")
        }
        var only: TextHit?, same: TextHit?, count = 0, similar = 0
        query.enumerate(text, truncated: truncated, path: path, identity: current) { hit in
            count += 1
            only = hit
            if current == identity { return hit.id != id }
            if hit.before == before && hit.after == after && hit.match == match {
                same = hit
                similar += 1
            }
            return similar < 2
        }
        try Task.checkCancellation()
        let located: TextHit?
        if current == identity { located = only?.id == id ? only : nil }
        else if similar == 1 { located = same }
        else { located = count == 1 ? only : nil }
        guard let located else { throw FileOpening.Failure(note: "命中已改变或无法唯一定位，请刷新结果") }
        let content = CodeContent(file: text, focus: located)
        let markdown = FileViewerModel.isMarkdown(absolute) ? MarkdownSource(text, hasOutline: false) : nil
        return FileOpening(root: root, identity: current, state: .text(content, isTruncated: truncated),
                           markdown: markdown, path: absolute, line: located.line)
    }
}

public struct TextQuery: Equatable, Sendable {
    public var term = ""
    public var caseSensitive = false
    public var wholeWord = false
    public var directory = ""
    public var extensions = ""
    public var includeIgnored = false

    public init() {}

    private var folder: String { directory.hasSuffix("/") ? String(directory.dropLast()) : directory }
    var problem: String? {
        if term.isEmpty { return "输入文字后开始查找" }
        if term.utf16.count > 256 || term.contains(where: \.isNewline) { return "请输入单行文字，最多 256 个 UTF-16 单元" }
        if !directory.isEmpty && !ProjectFiles.valid(folder) { return "请填写项目内的相对目录，例如 Sources" }
        return nil
    }

    private var suffixes: [String] {
        extensions.lowercased().split { $0 == "," || $0 == "，" || $0.isWhitespace }
            .map { $0.hasPrefix(".") ? String($0) : "." + $0 }
    }

    func includes(_ path: String) -> Bool {
        if !directory.isEmpty && !path.hasPrefix(folder + "/") { return false }
        if extensions.isEmpty { return true }
        let endings = suffixes
        return endings.isEmpty || endings.contains(where: path.lowercased().hasSuffix)
    }

    /// 与 CodeContent 一样只按 LF 计行，CRLF 不额外占一行。查原文，不能匹配查看器生成的省略提示。
    func enumerate(_ text: String, truncated: Bool, path: String, identity: ProjectFiles.Identity,
                   visit: (TextHit) -> Bool) {
        guard !term.isEmpty else { return }
        let source = text as NSString
        let options: NSString.CompareOptions = caseSensitive ? [.literal] : [.literal, .caseInsensitive]
        let length = source.length
        var cursor = 0, line = 1, start = 0, end = -1
        func endOfLine(_ from: Int) -> Int {
            min(length, source.range(of: "\n", options: .literal, range: NSRange(location: from, length: length - from)).location)
        }
        func word(at index: Int) -> Bool {
            guard index >= 0, index < length else { return false }
            let character = source.substring(with: source.rangeOfComposedCharacterSequence(at: index)).first
            return character == "_" || character?.isLetter == true || character?.isNumber == true
        }
        func excerpt(_ lower: Int, _ upper: Int) -> String {
            guard lower < upper else { return "" }
            return source.substring(with: NSRange(location: lower, length: upper - lower))
        }
        var previous = "", next = ""
        while cursor < length && !Task.isCancelled {
            let range = source.range(of: term, options: options, range: NSRange(location: cursor, length: length - cursor))
            guard range.location != NSNotFound, range.length > 0 else { break }
            cursor = NSMaxRange(range)
            if wholeWord && (word(at: range.location - 1) || word(at: cursor)) { continue }
            if range.location > end {
                var last = start
                while range.location > end {
                    if Task.isCancelled { return }
                    if end >= 0 { last = start; start = end + 1; line += 1 }
                    end = endOfLine(start)
                }
                if truncated && end == length { return }
                previous = excerpt(last, min(last + 160, start - 1)).trimmingCharacters(in: .newlines)
                let tail = excerpt(min(end + 1, length), min(end + 161, length))
                next = String(tail.prefix { !$0.isNewline })
            }
            let low = max(start, range.location - 72), high = min(end, cursor + 112)
            let before = (low > start ? "…" : "") + excerpt(low, range.location)
            let after = excerpt(cursor, high).trimmingCharacters(in: .newlines) + (high < end ? "…" : "")
            let hit = TextHit(path: path, line: line, before: before, match: source.substring(with: range), after: after,
                              previous: previous, next: next, offset: range.location - start,
                              absoluteOffset: range.location, identity: identity)
            if !visit(hit) { return }
        }
    }
}
