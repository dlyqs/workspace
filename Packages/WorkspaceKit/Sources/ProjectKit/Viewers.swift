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

    var content: CodeContent? {
        if case let .text(content, _, _) = self { return content }
        return nil
    }

    static func make(_ diff: GitDiff) async -> DiffState {
        if Task.isCancelled { return .empty }
        if diff.isBinary { return .message("二进制文件，无法显示差异") }
        if diff.lines.isEmpty && !diff.isTruncated { return .message("没有文本差异") }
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
    @ObservationIgnored weak var panel: ProjectWindowModel?
    let position = DiffPosition()
    private(set) var state = DiffState.empty
    private(set) var conflict: Conflict?
    @ObservationIgnored private(set) var fileIdentity: ProjectFiles.Identity?
    @ObservationIgnored private var loadedHead: String?
    private(set) var refreshing = false
    @ObservationIgnored private var limit = GitRepository.previewLimit
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored public var onChange: (() -> Void)?

    public init(session: ProjectSession) {
        self.session = session
        session.statusObservers[ObjectIdentifier(self)] = { [weak self] in self?.statusChanged() }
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
        show(change, restoring: nil)
    }

    func show(_ change: GitFileChange, restoring entry: ReadingHistory.Entry?) {
        if entry != nil || change.id != self.change?.id {
            position.reset(line: entry?.line ?? 1, expanded: entry?.expanded ?? false)
            limit = position.expanded ? 64 << 20 : GitRepository.previewLimit
            state = .loading
            fileIdentity = nil
            conflict = nil
        }
        self.change = change
        panel?.selectedChange = change.id
        onChange?()
        load()
    }

    func loadAll() {
        position.expanded = true
        panel?.recordChange(visit: false)
        limit = 64 << 20
        load()
    }

    /// 文件被暂存、提交或还原后跟随到仍然存在的条目。
    func statusChanged() {
        guard let change else { return }
        let status = session.status
        if let same = status?.changes.first(where: { $0.id == change.id }) {
            if same != change || loadedHead != status?.head { show(same) }
        } else if let other = status?.changes.first(where: { $0.path == change.path }) {
            show(other)
        } else {
            task?.cancel()
            self.change = nil
            panel?.selectedChange = nil
            if panel?.section == .changes { panel?.reviewSource = nil }
            refreshing = false
            conflict = nil
            state = .empty
            onChange?()
        }
    }

    private func load() {
        guard let change, let repository = session.repository, repository.isTrusted else { return }
        task?.cancel()
        let head = session.status?.head
        loadedHead = head
        refreshing = state.content != nil
        let file = session.absolutePath(change.path)
        task = Task { [limit] in
            defer { if !Task.isCancelled { refreshing = false } }
            @MainActor func current() -> Bool {
                !Task.isCancelled && self.change == change && session.repository?.gitDirectory == repository.gitDirectory
                    && session.status?.head == head && session.status?.changes.contains(change) == true
            }
            guard current() else { return }
            do {
                if change.area == .conflicted {
                    let contents = try await repository.conflict(change, limit: limit)
                    let built = await Task.detached(priority: .userInitiated) { Self.build(contents) }.value
                    guard current() else { return }
                    conflict = built
                    return
                }
                let working = change.area == .unstaged || change.area == .untracked
                let stamp = working ? ProjectFiles.identity(file) : nil
                let diff = try await repository.diff(change, source: .workingTree, limit: limit)
                guard current() else { return }
                let next = await DiffState.make(diff)
                guard current() else { return }
                if (working && stamp != ProjectFiles.identity(file)) || !change.matchesIndex(in: diff) {
                    state = .message("变更在读取时已更新，请重新读取差异")
                    session.refresh()
                    return
                }
                fileIdentity = stamp
                if let content = next.content { position.update(content, previous: state.content) }
                state = next
                conflict = nil
            } catch {
                guard current() else { return }
                conflict = nil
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
    struct Jump: Equatable { var line: Int; var highlight = false; let id = UUID() }
    @ObservationIgnored public private(set) var currentLine = 1
    @ObservationIgnored private var shouldRemember = false
    @ObservationIgnored private var restricted = false
    @ObservationIgnored private var needsPosition = true
    @ObservationIgnored weak var panel: ProjectWindowModel?
    let isPreview: Bool

    func scrolled(_ line: Double) {
        currentLine = max(1, Int(line))
        guard !isPreview else { return }
        panel?.recordFile(self, visit: false)
        session.updatePosition(path, line: currentLine)
    }

    func restorePosition() {
        jump = Jump(line: currentLine)
    }

    private func opened(at requested: Int? = nil, restoring entry: ReadingHistory.Entry? = nil) {
        guard case let .text(content, _) = state else { return }
        let initial = needsPosition
        if needsPosition || requested != nil {
            currentLine = min(content.lineCount, entry?.line ?? requested ?? session.lastLine(path) ?? 1)
            if let entry {
                mode = entry.mode
                if currentLine != entry.line {
                    let prefix = panel?.history.notice.map { $0 + "。" } ?? ""
                    panel?.history.notice = prefix + "文件已缩短，已定位到最后一行"
                }
            } else if requested != nil && isMarkdown && mode == .reading { mode = .source }
            jump = Jump(line: currentLine, highlight: requested != nil)
            needsPosition = false
        } else if currentLine > content.lineCount {
            currentLine = content.lineCount
            restorePosition()
            panel?.recordFile(self, visit: false)
        }
        if pendingAnchor == nil || markdown == nil {
            if shouldRemember || (initial && panel?.history.current == nil) { panel?.recordFile(self, visit: true) }
            else if entry != nil { panel?.recordFile(self, visit: false) }
        }
        if shouldRemember {
            shouldRemember = false
            session.remember(path, line: currentLine)
        }
    }


    private nonisolated static let limit = 10 << 20

    public let session: ProjectSession
    public private(set) var path: String
    private(set) var state = State.loading
    /// 仅 Markdown 文件才有。
    private(set) var markdown: MarkdownSource?
    public var mode = MarkdownMode.reading {
        didSet { if !needsPosition { panel?.recordFile(self, visit: false) } }
    }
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

    public init(session: ProjectSession, path: String, remember: Bool = false, opening: FileOpening? = nil, preview: Bool = false) {
        self.session = session
        self.path = path
        isPreview = preview
        shouldRemember = remember
        restricted = ProjectFiles.relative(path, in: session.path) != nil
        session.observe(self) { [weak self] directories, recursive in
            guard let self else { return }
            if recursive || directories.contains((self.path as NSString).deletingLastPathComponent) { self.load(force: false) }
        }
        watchOutside()
        if let opening { accept(opening) } else { load(force: true) }
    }

    func accept(_ opening: FileOpening, restoring entry: ReadingHistory.Entry? = nil) {
        task?.cancel()
        pendingAnchor = nil
        watcher = nil
        allowedImages = []
        restricted = true
        path = opening.path
        stamp = Self.stamp(path)
        markdown = opening.markdown
        state = opening.state
        needsPosition = true
        shouldRemember = entry == nil
        opened(at: opening.line, restoring: entry)
        if let source = markdown {
            task = Task {
                let outline = await Self.outline(source)
                if !Task.isCancelled { markdown = outline }
            }
        }
    }

    public func close() {
        task?.cancel()
        watcher = nil
        if !isPreview { session.saveRecents() }
        session.stopObserving(self)
    }

    public func show(_ path: String, anchor: String? = nil) {
        panel?.history.task?.cancel()
        pendingAnchor = anchor
        shouldRemember = true
        if path == self.path, case .text = state {
            opened()
            followAnchor()
            return
        }
        restricted = ProjectFiles.relative(path, in: session.path) != nil
        needsPosition = true
        currentLine = 1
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

    func jump(to heading: MarkdownHeading) {
        currentLine = heading.line
        jump = Jump(line: heading.line, highlight: true)
        guard !isPreview else { return }
        panel?.recordFile(self, visit: true)
        session.remember(path, line: currentLine)
    }

    private func followAnchor() {
        guard let anchor = pendingAnchor, let markdown else { return }
        pendingAnchor = nil
        if let heading = markdown.heading(slug: anchor) { jump(to: heading) }
        else { panel?.recordFile(self, visit: true) }
    }

    /// 项目内的文件直接打开，其余目标交给用户确认。
    func follow(_ link: String) {
        guard !isPreview else { return }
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

    func retry() {
        state = .loading
        load(force: true)
    }

    private nonisolated static func outline(_ source: MarkdownSource) async -> MarkdownSource {
        let work = Task.detached(priority: .userInitiated) { source.outlined() }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    private func load(force: Bool) {
        let latest = Self.stamp(path)
        guard force || latest != stamp else { return }
        stamp = latest
        task?.cancel()
        // 外部修改后需要目录才能找回阅读位置，因此只在首次打开时分两步。
        let isFirst = markdown == nil
        task = Task { [path, restricted] in
            guard !Task.isCancelled else { return }
            var (state, markdown) = await Task.detached(priority: .userInitiated) {
                Self.prepare(path, isMarkdown: Self.isMarkdown(path), restricted: restricted)
            }.value
            guard !Task.isCancelled else { return }
            if restricted && ProjectFiles.identity(path) == nil {
                self.state = .message("文件已移走或路径含链接，请重新选择")
                self.markdown = nil
                return
            }
            if isFirst {
                self.markdown = markdown
                self.state = state
                opened()
            }
            if let source = markdown { markdown = await Self.outline(source) }
            guard !Task.isCancelled else { return }
            if let old = self.markdown, let markdown, !isFirst, !needsPosition {
                let original = currentLine
                let work = Task.detached(priority: .userInitiated) { markdown.relocatedLine(original, from: old) }
                let moved = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled else { return }
                if original == currentLine && moved != currentLine {
                    scrolled(Double(moved))
                    restorePosition()
                }
            }
            self.markdown = markdown
            if !isFirst { self.state = state; opened() }
            followAnchor()
        }
    }

    private static func stamp(_ path: String) -> Stamp {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return Stamp(modified: attributes?[.modificationDate] as? Date, size: attributes?[.size] as? Int)
    }

    enum FileText { case text(String, isTruncated: Bool), message(String) }

    nonisolated static func prepare(_ path: String, isMarkdown: Bool, restricted: Bool = false) -> (State, MarkdownSource?) {
        switch read(path, restricted: restricted) {
        case let .message(message): (.message(message), nil)
        case let .text(text, isTruncated):
            (.text(CodeContent(file: text), isTruncated: isTruncated), isMarkdown ? MarkdownSource(text, hasOutline: false) : nil)
        }
    }

    nonisolated static func read(_ path: String, restricted: Bool, limit: Int = FileViewerModel.limit) -> FileText {
        // 管道和设备文件会让读取一直等待。
        var info = stat()
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | (restricted ? O_NOFOLLOW_ANY : 0))
        guard fd >= 0 else { return .message(errno == ENOENT ? "文件已不存在" : "没有权限读取此文件或路径含链接") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .message("不是普通文件，无法显示") }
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
    @ObservationIgnored weak var panel: ProjectWindowModel?
    let position = DiffPosition()
    @ObservationIgnored private var tips: [String] = []
    @ObservationIgnored private var loadedQuery: GitLogQuery?
    @ObservationIgnored private var graph = GitGraph()
    @ObservationIgnored private var located: String?
    @ObservationIgnored private var filteredSelection: (id: String, parent: String?, file: GitFileChange.ID?, line: Int, expanded: Bool)?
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

    func retry() {
        session.refresh()
        reload(force: true)
    }

    /// 引用或筛选条件变化后重新载入。只有用户手动重试才跳过去重。
    func reload(delay: Duration = .zero, force: Bool = false) {
        let tips = session.snapshot.tips(query.scope)
        guard session.isLoaded, force || tips != self.tips || query != loadedQuery else { return }
        // 仅引用变化时保留已翻到的深度，避免列表突然变短。
        let count = query == loadedQuery ? min(max(rows.count, Self.pageSize), 2000) : Self.pageSize
        self.tips = tips
        loadedQuery = query
        logTask?.cancel()
        isLoading = true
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
        guard let repository = session.repository else { isLoading = false; return }
        isLoading = true
        do {
            var commits = try await repository.log(query, tips: tips, skip: replacing ? 0 : skip, count: count)
            let received = commits.count
            var found: GitCommit?
            if replacing, !query.text.isEmpty, let exact = try await repository.commit(matching: query.text) {
                let authorMatches = query.author.isEmpty || "\(exact.author) <\(exact.email)>".localizedCaseInsensitiveContains(query.author)
                if authorMatches {
                    if query.scope == .all { found = exact }
                    else if let tip = tips.first, try await repository.includes(exact.id, in: tip) { found = exact }
                }
            }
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
            if let selection, !rows.contains(where: { $0.id == selection }) {
                filteredSelection = (selection, parent, file?.id, position.line, position.expanded)
                clearSelection()
            } else if selection == nil, let saved = filteredSelection,
                      let row = rows.first(where: { $0.id == saved.id }) {
                selection = saved.id
                filteredSelection = nil
                position.reset(line: saved.line, expanded: saved.expanded)
                loadFiles(row.commit, parent: saved.parent, restoring: saved.file)
            }
        } catch {
            // 已取消时由取代它的请求维护载入状态。
            guard !Task.isCancelled else { return }
            isLoading = false
            problem = GitText.describe(error).title
        }
    }

    private func clearSelection() {
        if panel?.section == .log { panel?.reviewSource = nil }
        detailTask?.cancel()
        diffTask?.cancel()
        selection = nil
        details = nil
        files = []
        parent = nil
        file = nil
        diff = .empty
        position.reset()
    }

    func select(_ commit: String?) {
        guard commit != selection else { return }
        filteredSelection = nil
        guard let commit, let row = rows.first(where: { $0.id == commit }) else { return clearSelection() }
        clearSelection()
        selection = commit
        loadFiles(row.commit, parent: row.commit.parents.first)
        panel?.recordLog(visit: true)
    }

    func compare(with parent: String) {
        guard let commit = details?.commit, commit.parents.contains(parent), parent != self.parent else { return }
        panel?.reviewSource = nil
        diffTask?.cancel()
        position.reset()
        files = []
        file = nil
        diff = .empty
        loadFiles(commit, parent: parent)
        panel?.recordLog(visit: true)
    }

    private func loadFiles(_ commit: GitCommit, parent: String?, restoring id: GitFileChange.ID? = nil) {
        guard let repository = session.repository else { return }
        self.parent = parent
        detailTask?.cancel()
        detailTask = Task {
            do {
                async let details = repository.details(commit.id)
                async let files = repository.files(of: commit.id, parent: parent)
                let result = (try await details, try await files)
                guard !Task.isCancelled else { return }
                guard self.selection == commit.id, self.parent == parent, session.repository?.gitDirectory == repository.gitDirectory else { return }
                self.details = result.0
                self.files = result.1
                if let id, let restored = result.1.first(where: { $0.id == id }) {
                    loadDiff(restored, limit: position.expanded ? 64 << 20 : GitRepository.previewLimit)
                }
            } catch {
                if !Task.isCancelled { problem = GitText.describe(error).title }
            }
        }
    }

    func select(_ file: GitFileChange?, limit: Int = GitRepository.previewLimit) {
        let changed = self.file?.id != file?.id
        if changed {
            panel?.reviewSource = nil
            position.reset()
        }
        position.expanded = limit > GitRepository.previewLimit
        loadDiff(file, limit: limit)
        panel?.recordLog(visit: changed && file != nil)
    }

    func restore(_ details: GitCommitDetails, parent: String?, files: [GitFileChange], file: GitFileChange?, entry: ReadingHistory.Entry) {
        filteredSelection = nil
        clearSelection()
        if !rows.contains(where: { $0.id == details.commit.id }) {
            // 被当前筛选条件排除或已翻出列表时，使用现有的提交编号定位。
            query = GitLogQuery()
            query.text = details.commit.id
            reload()
        }
        selection = details.commit.id
        self.details = details
        self.files = files
        self.parent = parent
        position.reset(line: entry.line, expanded: entry.expanded)
        loadDiff(file, limit: entry.expanded ? 64 << 20 : GitRepository.previewLimit)
    }

    private func loadDiff(_ file: GitFileChange?, limit: Int) {
        diffTask?.cancel()
        self.file = file
        guard let file, let commit = selection, let repository = session.repository else { diff = .empty; return }
        if limit == GitRepository.previewLimit || position.line > 1 { diff = .loading }
        diffTask = Task { [parent] in
            do {
                let state = await DiffState.make(try await repository.diff(file, source: .commit(commit, parent: parent), limit: limit))
                guard !Task.isCancelled, self.selection == commit, self.parent == parent, self.file == file,
                      session.repository?.gitDirectory == repository.gitDirectory else { return }
                if let content = state.content { position.update(content, previous: diff.content) }
                diff = state
            } catch {
                if !Task.isCancelled { diff = .message(GitText.describe(error).title) }
            }
        }
    }
}
