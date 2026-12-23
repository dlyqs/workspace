import Foundation
import GitKit
import Observation
import ReaderKit
import UniformTypeIdentifiers

/// 单个文件差异的显示状态。
enum DiffState {
    case empty, loading
    case text(CodeContent, summary: String, isTruncated: Bool)
    case message(String)

    static func make(_ diff: GitDiff) async -> DiffState {
        if diff.isBinary { return .message("二进制文件，无法显示差异") }
        if diff.lines.isEmpty { return .message(diff.isTruncated ? "内容过大，无法显示" : "没有文本差异") }
        let content = await Task.detached(priority: .userInitiated) { CodeContent(diff: diff) }.value
        return .text(content, summary: "+\(diff.added) −\(diff.removed)", isTruncated: diff.isTruncated)
    }
}

/// 工作区变更：显示列表中选中的文件。
@MainActor @Observable
public final class ChangeViewerModel {
    struct Conflict {
        var ours: CodeContent?
        var theirs: CodeContent?
        var result: CodeContent?
        var note: String?
    }

    public let session: ProjectSession
    public private(set) var change: GitFileChange?
    private(set) var state = DiffState.empty
    private(set) var conflict: Conflict?
    @ObservationIgnored private var limit = GitRepository.previewLimit
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored public var onChange: (() -> Void)?

    public init(session: ProjectSession) {
        self.session = session
        session.observe(self) { [weak self] directories, recursive in
            guard let self, let change = self.change, change.area != .staged else { return }
            let parent = (self.session.absolutePath(change.path) as NSString).deletingLastPathComponent
            if recursive || directories.contains(parent) { self.load() }
        }
    }

    public func close() {
        task?.cancel()
        session.stopObserving(self)
    }

    public func show(_ change: GitFileChange) {
        if change.id != self.change?.id {
            limit = GitRepository.previewLimit
            state = .loading
            conflict = nil
        }
        self.change = change
        onChange?()
        load()
    }

    func loadAll() {
        limit = 64 << 20
        load()
    }

    /// 文件被暂存、提交或还原后跟随到仍然存在的条目。
    func statusChanged() {
        guard let change, let status = session.status else { return }
        if let same = status.changes.first(where: { $0.id == change.id }) {
            if same != change { show(same) }
        } else if let other = status.changes.first(where: { $0.path == change.path }) {
            show(other)
        } else {
            task?.cancel()
            self.change = nil
            conflict = nil
            state = .empty
            onChange?()
        }
    }

    private func load() {
        guard let change, let repository = session.repository, repository.isTrusted else { return }
        task?.cancel()
        task = Task { [limit] in
            do {
                if change.area == .conflicted {
                    let contents = try await repository.conflict(change, limit: limit)
                    let built = await Task.detached(priority: .userInitiated) { Self.build(contents) }.value
                    guard !Task.isCancelled else { return }
                    conflict = built
                    return
                }
                let state = await DiffState.make(try await repository.diff(change, source: .workingTree, limit: limit))
                // 取消后到达的结果属于上一个文件。
                guard !Task.isCancelled else { return }
                self.state = state
                conflict = nil
            } catch {
                guard !Task.isCancelled else { return }
                state = .message(GitText.describe(error).title)
            }
        }
    }

    func finishLoading() async { await task?.value }

    private nonisolated static func build(_ contents: GitConflictContents) -> Conflict {
        func text(_ version: GitConflictContents.Version?) -> CodeContent? {
            version.flatMap { $0.isBinary ? nil : CodeContent(file: $0.text) }
        }
        let versions = [contents.ours, contents.theirs, contents.result].compactMap { $0 }
        let note = versions.contains { $0.isBinary } ? "包含二进制内容，只能整份采用一方"
            : versions.contains { $0.isTruncated } ? "文件较大，只显示开头部分" : nil
        return Conflict(ours: text(contents.ours), theirs: text(contents.theirs), result: text(contents.result), note: note)
    }
}

public enum MarkdownMode: String, CaseIterable, Sendable {
    case reading, source, split

    var title: String {
        switch self {
        case .reading: "阅读"
        case .source: "源码"
        case .split: "并排"
        }
    }
}

/// 只读文件视图。
@MainActor @Observable
public final class FileViewerModel {
    enum State: Sendable {
        case loading
        case text(CodeContent, isTruncated: Bool)
        case message(String)
    }

    /// 需要跳转到的源码行。每次请求标识不同，重复跳到同一处也有效。
    struct Jump: Equatable { var line: Int; let id = UUID() }

    private nonisolated static let limit = 10 << 20

    public let session: ProjectSession
    public private(set) var path: String
    private(set) var state = State.loading
    /// 仅 Markdown 文件才有。
    private(set) var markdown: MarkdownSource?
    public var mode = MarkdownMode.reading
    private(set) var jump: Jump?
    private var allowedImages: Set<String> = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var stamp: Stamp?
    @ObservationIgnored private var pendingAnchor: String?
    /// 项目外的文件不在会话的监听范围内。
    @ObservationIgnored private var watcher: FileWatcher?
    /// 打开前需要用户确认的目标。
    @ObservationIgnored public var onConfirm: ((MarkdownTarget) -> Void)?
    /// 链接指向目录时，在目录树中定位。
    @ObservationIgnored var onLocate: ((_ path: String) -> Void)?
    @ObservationIgnored public var onChange: (() -> Void)?

    private struct Stamp: Equatable { var modified: Date?; var size: Int? }

    public init(session: ProjectSession, path: String) {
        self.session = session
        self.path = path
        session.observe(self) { [weak self] directories, recursive in
            guard let self else { return }
            if recursive || directories.contains((self.path as NSString).deletingLastPathComponent) { self.load(force: false) }
        }
        watchOutside()
        load(force: true)
    }

    public func close() {
        task?.cancel()
        watcher = nil
        session.stopObserving(self)
    }

    public func show(_ path: String, anchor: String? = nil) {
        pendingAnchor = anchor
        guard path != self.path else { return followAnchor() }
        self.path = path
        state = .loading
        markdown = nil
        jump = nil
        allowedImages = []
        watchOutside()
        load(force: true)
        onChange?()
    }

    private func watchOutside() {
        guard !path.hasPrefix(session.path == "/" ? "/" : session.path + "/") else { watcher = nil; return }
        let parent = (path as NSString).deletingLastPathComponent
        watcher = FileWatcher(paths: [parent]) { [weak self] _ in Task { @MainActor in self?.load(force: false) } }
    }

    // MARK: Markdown

    public var isMarkdown: Bool { Self.isMarkdown(path) }
    nonisolated static func isMarkdown(_ path: String) -> Bool { ["md", "markdown"].contains((path as NSString).pathExtension.lowercased()) }

    var resources: MarkdownResources {
        MarkdownResources(directory: (path as NSString).deletingLastPathComponent, root: session.path, allowed: allowedImages)
    }

    func jump(to heading: MarkdownHeading) { jump = Jump(line: heading.line) }

    private func followAnchor() {
        guard let anchor = pendingAnchor, let markdown else { return }
        pendingAnchor = nil
        if let heading = markdown.heading(slug: anchor) { jump(to: heading) }
    }

    /// 项目内的文件直接打开，其余目标交给用户确认。
    func follow(_ link: String) {
        switch resources.target(link) {
        case let .anchor(name): pendingAnchor = name; followAnchor()
        case let .file(path, anchor, isInside: true): openFile(path, anchor: anchor)
        case let target: onConfirm?(target)
        }
    }

    /// 用户已确认打开项目之外的文件。图片只在原文中显示。
    public func confirmed(_ path: String, anchor: String?) {
        if Self.isImage(path) { allowedImages.insert(path) } else { openFile(path, anchor: anchor) }
    }

    private func openFile(_ path: String, anchor: String?) {
        var isDirectory: ObjCBool = false
        // 只读视图不显示目录，改为在目录树中定位。
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
            onLocate?(path)
        } else { show(path, anchor: anchor) }
    }

    public nonisolated static func isImage(_ path: String) -> Bool {
        UTType(filenameExtension: (path as NSString).pathExtension)?.conforms(to: .image) == true
    }

    func finishLoading() async { await task?.value }

    private func load(force: Bool) {
        let latest = Self.stamp(path)
        guard force || latest != stamp else { return }
        stamp = latest
        task?.cancel()
        // 外部修改后需要目录才能找回阅读位置，因此只在首次打开时分两步。
        let isFirst = markdown == nil
        task = Task { [path] in
            var (state, markdown) = await Task.detached(priority: .userInitiated) {
                Self.prepare(path, isMarkdown: Self.isMarkdown(path))
            }.value
            guard !Task.isCancelled else { return }
            if isFirst {
                self.markdown = markdown
                self.state = state
            }
            if let source = markdown { markdown = await Task.detached(priority: .userInitiated) { source.outlined() }.value }
            guard !Task.isCancelled else { return }
            self.markdown = markdown
            if !isFirst { self.state = state }
            followAnchor()
        }
    }

    private static func stamp(_ path: String) -> Stamp {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return Stamp(modified: attributes?[.modificationDate] as? Date, size: attributes?[.size] as? Int)
    }

    private enum FileText { case text(String, isTruncated: Bool), message(String) }

    nonisolated static func prepare(_ path: String, isMarkdown: Bool) -> (State, MarkdownSource?) {
        switch read(path) {
        case let .message(message): (.message(message), nil)
        case let .text(text, isTruncated):
            (.text(CodeContent(file: text), isTruncated: isTruncated), isMarkdown ? MarkdownSource(text, hasOutline: false) : nil)
        }
    }

    private nonisolated static func read(_ path: String) -> FileText {
        // 管道和设备文件会让读取一直等待。
        var info = stat()
        guard stat(path, &info) == 0 else { return .message("文件已不存在") }
        guard info.st_mode & S_IFMT == S_IFREG else { return .message("不是普通文件，无法显示") }
        guard let handle = FileHandle(forReadingAtPath: path) else { return .message("没有权限读取此文件") }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit) ?? Data() else { return .message("无法读取此文件") }
        let truncated = info.st_size > limit
        // UTF-16 文本也含 NUL，先按字节序标记识别。
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) {
            return .text(text, isTruncated: truncated)
        }
        if data.prefix(8192).contains(0) { return .message("二进制文件，无法显示") }
        if let text = String(data: data, encoding: .utf8) { return .text(text, isTruncated: truncated) }
        let chinese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if !truncated, let text = String(data: data, encoding: chinese) { return .text(text, isTruncated: false) }
        let text = String(decoding: data, as: UTF8.self)
        return .text(text, isTruncated: truncated)
    }
}

/// Git 日志。
@MainActor @Observable
public final class GitLogModel {
    struct Row: Identifiable, Equatable {
        var commit: GitCommit
        var graph: GitGraph.Row?
        var id: String { commit.id }
    }

    public let session: ProjectSession
    var query = GitLogQuery()
    private(set) var rows: [Row] = []
    private(set) var isLoading = false
    private(set) var hasMore = false
    private(set) var problem: String?
    private(set) var selection: String?
    private(set) var details: GitCommitDetails?
    private(set) var files: [GitFileChange] = []
    private(set) var parent: String?
    private(set) var file: GitFileChange?
    private(set) var diff = DiffState.empty
    @ObservationIgnored private var tips: [String] = []
    @ObservationIgnored private var loadedQuery: GitLogQuery?
    @ObservationIgnored private var graph = GitGraph()
    @ObservationIgnored private var located: String?
    @ObservationIgnored private var skip = 0
    @ObservationIgnored private var logTask: Task<Void, Never>?
    @ObservationIgnored private var detailTask: Task<Void, Never>?
    @ObservationIgnored private var diffTask: Task<Void, Never>?

    static let pageSize = 200

    public init(session: ProjectSession) { self.session = session }

    public func close() { [logTask, detailTask, diffTask].forEach { $0?.cancel() } }
    func finishLoading() async {
        await logTask?.value
        await detailTask?.value
        await diffTask?.value
    }

    /// 引用或筛选条件变化后重新载入。两者都没变时不做任何事。
    func reload(delay: Duration = .zero) {
        let tips = session.snapshot.tips(query.scope)
        guard session.isLoaded, tips != self.tips || query != loadedQuery else { return }
        // 仅引用变化时保留已翻到的深度，避免列表突然变短。
        let count = query == loadedQuery ? min(max(rows.count, Self.pageSize), 2000) : Self.pageSize
        self.tips = tips
        loadedQuery = query
        logTask?.cancel()
        logTask = Task { [query] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await fetch(query, count: count, replacing: true)
        }
    }

    func loadMore() {
        guard hasMore, !isLoading else { return }
        logTask = Task { [query] in await fetch(query, count: Self.pageSize, replacing: false) }
    }

    private func fetch(_ query: GitLogQuery, count: Int, replacing: Bool) async {
        guard let repository = session.repository else { return }
        isLoading = true
        do {
            var commits = try await repository.log(query, tips: tips, skip: replacing ? 0 : skip, count: count)
            let received = commits.count
            var found: GitCommit?
            if replacing, !query.text.isEmpty { found = try await repository.commit(matching: query.text) }
            try Task.checkCancellation()
            if replacing {
                graph = GitGraph()
                located = found?.id
                if let found { commits = [found] + commits.filter { $0.id != found.id } }
            } else if let located { commits.removeAll { $0.id == located } }
            let added = commits.map { Row(commit: $0, graph: query.isFiltered ? nil : graph.append($0)) }
            rows = replacing ? added : rows + added
            skip = (replacing ? 0 : skip) + received
            hasMore = received == count
            problem = nil
            isLoading = false
            if let selection, !rows.contains(where: { $0.id == selection }) { clearSelection() }
        } catch {
            // 已取消时由取代它的请求维护载入状态。
            guard !Task.isCancelled else { return }
            isLoading = false
            problem = GitText.describe(error).title
        }
    }

    private func clearSelection() {
        detailTask?.cancel()
        diffTask?.cancel()
        selection = nil
        details = nil
        files = []
        parent = nil
        file = nil
        diff = .empty
    }

    func select(_ commit: String?) {
        guard commit != selection else { return }
        guard let commit, let row = rows.first(where: { $0.id == commit }) else { return clearSelection() }
        clearSelection()
        selection = commit
        loadFiles(row.commit, parent: row.commit.parents.first)
    }

    func compare(with parent: String) {
        guard let commit = details?.commit else { return }
        file = nil
        diff = .empty
        loadFiles(commit, parent: parent)
    }

    private func loadFiles(_ commit: GitCommit, parent: String?) {
        guard let repository = session.repository else { return }
        self.parent = parent
        detailTask?.cancel()
        detailTask = Task {
            do {
                async let details = repository.details(commit.id)
                async let files = repository.files(of: commit.id, parent: parent)
                let result = (try await details, try await files)
                guard !Task.isCancelled else { return }
                self.details = result.0
                self.files = result.1
            } catch {
                if !Task.isCancelled { problem = GitText.describe(error).title }
            }
        }
    }

    func select(_ file: GitFileChange?, limit: Int = GitRepository.previewLimit) {
        diffTask?.cancel()
        self.file = file
        guard let file, let commit = selection, let repository = session.repository else { diff = .empty; return }
        if limit == GitRepository.previewLimit { diff = .loading }
        diffTask = Task { [parent] in
            do {
                let state = await DiffState.make(try await repository.diff(file, source: .commit(commit, parent: parent), limit: limit))
                if !Task.isCancelled { diff = state }
            } catch {
                if !Task.isCancelled { diff = .message(GitText.describe(error).title) }
            }
        }
    }
}
