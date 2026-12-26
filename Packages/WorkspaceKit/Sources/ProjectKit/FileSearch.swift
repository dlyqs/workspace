import Foundation
import Observation
import ReaderKit

public struct RecentFile: Codable, Sendable, Equatable {
    public let path: String
    public var line: Int
}

/// 预处理一次文件名与单词边界，热查询不分配每个候选的路径分量。
struct FileCandidate: Sendable {
    let path: String
    let directory: String
    let key: String
    let name: String
    let words: [String]

    static func parent(_ path: String) -> String {
        path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
    }

    init(_ path: String) {
        self.path = path
        directory = Self.parent(path)
        key = path.precomposedStringWithCanonicalMapping.lowercased()
        let base = String(path.dropFirst(directory.isEmpty ? 0 : directory.count + 1)).precomposedStringWithCanonicalMapping
        name = base.lowercased()
        var parts = [String](), word = ""
        for character in base {
            let separator = !character.isLetter && !character.isNumber
            if separator || character.isUppercase {
                if !word.isEmpty { parts.append(word.lowercased()); word = "" }
            }
            if !separator { word.append(character) }
        }
        if !word.isEmpty { parts.append(word.lowercased()) }
        words = parts
    }

    func abbreviated(_ needle: String) -> Bool {
        guard words.count > 1, needle.utf8.count > 1, words.first?.utf8.first == needle.utf8.first else { return false }
        var rest = needle.utf8[...]
        for word in words {
            for byte in word.utf8 {
                guard byte == rest.first else { break }
                rest = rest.dropFirst()
                if rest.isEmpty { return true }
            }
        }
        return false
    }
}

public struct FileMatch: Identifiable, Equatable, Sendable {
    public let path: String
    public let line: Int?
    public var id: String { path }
    public var name: String { String(path.split(separator: "/").last ?? "") }
}

struct FileQuery: Sendable {
    let literal: String
    let term: String
    let line: Int?
    let segments: [String]

    init(_ query: String) {
        literal = query.precomposedStringWithCanonicalMapping.lowercased()
        if let colon = literal.lastIndex(of: ":"), colon != literal.startIndex,
           !literal[literal.index(after: colon)...].isEmpty,
           literal[literal.index(after: colon)...].utf8.allSatisfy({ (48...57).contains($0) }) {
            term = String(literal[..<colon])
            line = Int(literal[literal.index(after: colon)...]) ?? 0
        } else {
            term = literal
            line = nil
        }
        segments = term.components(separatedBy: "/")
    }

    private func rank(_ file: FileCandidate) -> Int? {
        if file.key == term { return 0 }
        if segments.count > 1 {
            guard file.key.contains("/") else { return nil }
            if file.key.hasPrefix(term) { return 2 }
            let parts = file.key.split(separator: "/")
            guard parts.count >= segments.count else { return nil }
            var offset = 0
            for component in segments.dropLast() {
                guard !component.isEmpty, let index = parts[offset...].dropLast().firstIndex(where: { $0.contains(component) }) else { return nil }
                offset = index + 1
            }
            let last = segments.last!
            if last.isEmpty || file.name.hasPrefix(last) { return 2 }
            if file.abbreviated(last) { return 3 }
            return file.name.contains(last) ? 4 : nil
        }
        if file.name == term { return 1 }
        if file.name.hasPrefix(term) { return 2 }
        if file.abbreviated(term) { return 3 }
        return file.name.contains(term) ? 4 : nil
    }

    func matches(_ files: [FileCandidate], recent: [RecentFile], limit: Int, keeping: String?) -> [FileMatch] {
        let order = Dictionary(uniqueKeysWithValues: recent.enumerated().map { ($0.element.path, $0.offset) })
        var results: [(rank: Int, recent: Int, path: String)] = []
        for (index, file) in files.enumerated() {
            if index % 256 == 0, Task.isCancelled { return [] }
            // 先匹配包含冒号的完整文件名，再解释行号。
            let literalRank = line == nil ? nil : file.key == literal ? -2 : file.name == literal ? -1 : nil
            if let score = literalRank ?? rank(file) {
                results.append((score, order[file.path] ?? .max, file.path))
            }
        }
        guard !Task.isCancelled else { return [] }
        results.sort { ($0.rank, $0.recent, $0.path) < ($1.rank, $1.recent, $1.path) }
        var visible = Array(results.prefix(limit))
        if let keeping, let selected = results.dropFirst(limit).first(where: { $0.path == keeping }) {
            visible.append(selected)
        }
        return visible.map { FileMatch(path: $0.path, line: $0.rank < 0 ? nil : line) }
    }
}

/// 浮层专属状态，不持有视图。切换过滤范围只影响当前查询。
@MainActor @Observable public final class FileSearch {
    public let session: ProjectSession
    public var query = "" { didSet { if query != oldValue { reset() } } }
    public var includeIgnored = false { didSet { if includeIgnored != oldValue { attach() } } }
    public private(set) var results: [FileMatch] = []
    public private(set) var selected: FileMatch? {
        didSet { if selected != oldValue { previewSelection() } }
    }
    public private(set) var preview: FilePreview?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    public private(set) var status = ""
    public private(set) var searching = false
    public private(set) var missing: Set<String> = []
    public private(set) var hasMore = false
    public var isRecent: Bool { query.isEmpty && !session.recentFiles.isEmpty }
    @ObservationIgnored private var index: ProjectFileIndex
    @ObservationIgnored private let id = UUID()
    @ObservationIgnored private var manual: String?
    @ObservationIgnored private var limit = 100
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var validation: Task<Void, Never>?
    @ObservationIgnored public var onChange: (() -> Void)?

    public init(session: ProjectSession) {
        self.session = session
        index = session.fileIndex
        attach(initial: true)
    }

    private func attach(initial: Bool = false) {
        index.remove(id)
        if includeIgnored {
            index = ProjectFileIndex(root: session.path)
            index.configure(client: nil, includeIgnored: true)
            session.observe(self) { [weak self] in self?.index.changed($0, recursive: $1) }
        } else {
            session.stopObserving(self)
            index = session.fileIndex
        }
        index.observe(id) { [weak self] in self?.refresh() }
        // 最近记录是直接可用的目标。没有最近记录时，先让查询框获得焦点，
        // 再排版缓存中的默认文件列表。若用户已经输入，reset 会取消这次填充。
        if initial, !isRecent, !index.listing.entries.isEmpty {
            searching = true
            task = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                apply(index.listing.entries.prefix(limit + 1).map { FileMatch(path: $0.path, line: nil) })
            }
        } else { reset() }
    }

    /// 只在输入或明确移动选中项后预览。打开空查询不会读取最近文件的内容。
    private func previewSelection() {
        previewTask?.cancel()
        preview = nil
        guard let selected, manual != nil || !query.isEmpty else { return }
        previewTask = Task { [weak self, root = session.path] in
            do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
            let work = Task.detached(priority: .userInitiated) { FilePreview.read(selected, root: root) }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, self?.selected == selected else { return }
            self?.preview = result
        }
    }

    public func close() {
        previewTask?.cancel()
        preview = nil
        task?.cancel()
        validation?.cancel()
        index.remove(id)
        session.stopObserving(self)
        onChange = nil
    }

    public func retry() { onChange?(); previewSelection(); index.rebuild() }
    public func showMore() { limit += 100; refresh() }
    public func remove(_ path: String? = nil) { session.removeRecent(path); reset() }
    public func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex(where: { $0.id == selected?.id }) ?? 0
        let next = results[min(max(0, current + delta), results.count - 1)]
        manual = next.id
        selected = next
        onChange?()
    }

    private func reset() {
        onChange?()
        selected = nil
        manual = nil
        limit = 100
        results = []
        missing = []
        refresh()
    }

    private func refresh() {
        task?.cancel()
        validation?.cancel()
        let recent = session.recentFiles
        if isRecent {
            apply(recent.map { FileMatch(path: $0.path, line: nil) })
            validation = Task.detached { [weak self, root = session.path] in
                let missing = Set(recent.compactMap { ProjectFiles.identity(root + "/" + $0.path) == nil ? $0.path : nil })
                await self?.setMissing(missing)
            }
        } else if query.isEmpty {
            apply(index.listing.entries.prefix(limit + 1).map { FileMatch(path: $0.path, line: nil) })
        } else {
            searching = true
            status = index.scanning ? "正在建立文件清单…" : "正在匹配…"
            task = Task.detached(priority: .userInitiated) { [weak self, query, files = index.listing.entries, limit, manual] in
                let matches = FileQuery(query).matches(files, recent: recent, limit: limit + 1, keeping: manual)
                await self?.apply(matches)
            }
        }
    }

    private func setMissing(_ missing: Set<String>) {
        if !Task.isCancelled { self.missing = missing }
    }

    private func apply(_ matches: [FileMatch]) {
        guard !Task.isCancelled else { return }
        searching = false
        hasMore = matches.count > limit
        results = Array(matches.prefix(limit))
        if let manual, let match = matches.first(where: { $0.id == manual }), !results.contains(match) {
            results.append(match)
        }
        // 手动选择消失时先停住，不能让回车打开另一项。
        if let manual { selected = results.first(where: { $0.id == manual }) }
        else { selected = results.first }
        var notes = [String]()
        if manual != nil && selected == nil { notes.append("所选文件已失效，请重新选择") }
        else if isRecent { notes.append("最近打开") }
        else if query.isEmpty { notes.append("输入文件名、相对路径或 文件名:行号") }
        else if !results.isEmpty { notes.append(hasMore ? "前 \(limit) 个文件" : "\(results.count) 个文件") }
        if index.scanning { notes.append("正在建立文件清单…") }
        else if let error = index.listing.failure { notes.append(error) }
        else if results.isEmpty { notes.append(query.isEmpty ? "目录内没有可查找的文件" : "没有匹配，试试缩短路径") }
        if !index.listing.skipped.isEmpty { notes.append("跳过了 \(index.listing.skipped.count) 个无法读取的目录或文件") }
        status = notes.joined(separator: " · ")
    }
}

/// 确认后先后台准备，失败时仍可在原浮层修改查询。只有复核通过后才改变面板或创建标签。
public struct FileOpening: Sendable {
    public struct Failure: LocalizedError, Sendable {
        let note: String
        public var errorDescription: String? { note }
    }

    let root: String
    let identity: ProjectFiles.Identity
    let state: FileViewerModel.State
    let markdown: MarkdownSource?
    public let path: String
    public let line: Int?

    public static func prepare(_ match: FileMatch, root: String) throws -> FileOpening {
        guard ProjectFiles.valid(match.path), !ProjectFiles.broad(root) else { throw Failure(note: "请在具体项目目录内查找") }
        let path = root + "/" + match.path
        guard let identity = ProjectFiles.identity(path) else { throw Failure(note: "文件已移走、无权访问或路径含链接，请刷新或移除记录") }
        try Task.checkCancellation()
        let (state, markdown) = FileViewerModel.prepare(path, isMarkdown: FileViewerModel.isMarkdown(path), restricted: true)
        if case let .message(message) = state { throw Failure(note: message + "，请选择其他文件") }
        if let line = match.line, case let .text(content, truncated) = state {
            guard line > 0 else { throw Failure(note: "行号从 1 开始，请修改行号") }
            if truncated && line >= content.lineCount { throw Failure(note: "目标行超出前 10 MiB，请改选更早的行或去掉行号") }
            if line > content.lineCount { throw Failure(note: "文件只有 \(content.lineCount) 行，请修改行号") }
        }
        try Task.checkCancellation()
        return FileOpening(root: root, identity: identity, state: state, markdown: markdown, path: path, line: match.line)
    }

    public func isCurrent(in root: String) -> Bool {
        self.root == root && ProjectFiles.identity(path) == identity
    }
}
