import Foundation
import GitKit
import Observation
import ReaderKit
import WorkspaceCore

/// 由工作台提供给项目窗口的能力。
public struct ProjectWindowHost {
    public var present: @MainActor (OperationPrompt) -> Void
    /// 在另一个窗口打开同一项目。
    public var open: @MainActor (ProjectPane) -> Void
    public var openTerminal: @MainActor (_ directory: String) -> Void
    public var openExternally: @MainActor (_ path: String) -> Void
    /// 打开文档链接前需要用户确认。
    public var confirmLink: @MainActor (MarkdownTarget, FileViewerModel) -> Void
    /// 视图、文件或固定状态变化。
    public var changed: @MainActor () -> Void

    public init(present: @escaping @MainActor (OperationPrompt) -> Void, open: @escaping @MainActor (ProjectPane) -> Void,
                openTerminal: @escaping @MainActor (String) -> Void, openExternally: @escaping @MainActor (String) -> Void,
                confirmLink: @escaping @MainActor (MarkdownTarget, FileViewerModel) -> Void, changed: @escaping @MainActor () -> Void) {
        self.present = present
        self.open = open
        self.openTerminal = openTerminal
        self.openExternally = openExternally
        self.confirmLink = confirmLink
        self.changed = changed
    }
}

/// 一个项目窗口的视图状态。目录与仓库状态在 `session` 中，由同一项目的各窗口共用。
@MainActor @Observable
public final class ProjectWindowModel {
    public let session: ProjectSession
    @ObservationIgnored public let actions: GitActions
    @ObservationIgnored let host: ProjectWindowHost
    @ObservationIgnored private weak var library: ProjectLibrary?

    /// 用户选择的输入区域，与当前同屏显示的其他区域分开保存。
    private var selected: ProjectView
    public private(set) var arrangement: ProjectArrangement
    public private(set) var fileFraction: Double
    public private(set) var terminalFraction: Double
    public private(set) var gitUnavailable = false
    /// 并排时外层标题栏已有分支操作，窄 Git 区不再重复。
    public var isSideBySide = false
    public private(set) var terminalCollapsed: Bool
    private var previous: ProjectView?
    private var lastContent: ProjectView
    public private(set) var isPinned: Bool
    public private(set) var section: GitSection
    public private(set) var viewer: FileViewerModel?
    private(set) var preview: FileViewerModel?
    public var isPreviewing: Bool { preview != nil }
    let history = ReadingHistory()
    public var textSearch: TextSearch?
    @ObservationIgnored private var locating: Task<Void, Never>?
    private var savedFile: String?
    @ObservationIgnored private(set) lazy var changes = makeChanges()
    @ObservationIgnored private(set) lazy var log = makeLog()
    @ObservationIgnored private var closers: [() -> Void] = []

    var selectedChange: GitFileChange.ID?
    var changeFilter = ""
    var reviewSource: ReviewSource?

    func visibleChanges(in area: GitFileChange.Area, status: GitStatus) -> [GitFileChange] {
        status.changes.filter { change in
            change.area == area && (changeFilter.isEmpty || change.path.localizedStandardContains(changeFilter)
                || change.originalPath?.localizedStandardContains(changeFilter) == true)
        }
    }
    /// 切换列表不应为了显示位置而首次加载 Git 视图。
    public var reviewPath: String? { section == .changes ? selectedChange?.path : nil }
    var showsCommitForm = false
    static let reviewOrder: [GitFileChange.Area] = [.conflicted, .unstaged, .staged, .untracked]
    var treeSelection: String?
    /// 需要滚动到的行，界面处理后清除。
    var revealed: String?
    /// 窄窗口中临时展开列表。
    @Observable final class ListState {
        var isOpen = false
        var width: CGFloat = 220
    }
    let fileList = ListState()
    let gitList = ListState()
    var showsBranches = false { didSet { if showsBranches { branchFilter = "" } } }
    var branchFilter = ""

    public init(session: ProjectSession, pane: ProjectPane, library: ProjectLibrary, host: ProjectWindowHost) {
        self.session = session
        self.library = library
        self.host = host
        actions = GitActions(session: session, present: host.present)
        selected = pane.view
        arrangement = pane.arrangement
        fileFraction = Self.normalizedWidth(pane.fileFraction)
        terminalFraction = ProjectArrangement.terminalFraction(pane.terminalFraction)
        if pane.arrangement == .comparison && pane.view == .terminal { selected = pane.lastContent == .git ? .git : .files }
        terminalCollapsed = pane.arrangement.hasTerminal && pane.view != .terminal && pane.terminalCollapsed == true
        previous = pane.previousRegion
        lastContent = pane.view == .terminal ? (pane.lastContent == .git ? .git : .files) : pane.view
        isPinned = pane.isPinned
        section = pane.section
        savedFile = pane.file
        session.attach(self)
    }

    public func close() {
        textSearch?.close()
        textSearch = nil
        history.task?.cancel()
        locating?.cancel()
        preview?.close()
        session.detach(self)
        viewer?.close()
        closers.forEach { $0() }
    }

    // MARK: 视图

    /// 由对象决定。仓库识别完成前保留用户上次选择的 Git 视图，避免启动时闪动。
    public var availableViews: [ProjectView] {
        let hasGit = session.repository != nil || (!session.isLoaded && (selected == .git || lastContent == .git))
        return hasGit ? [.terminal, .files, .git] : [.terminal, .files]
    }

    public var availableLayouts: [ProjectArrangement] {
        guard !isPinned else { return [.single] }
        return ProjectArrangement.allCases.filter { !$0.comparesFiles || availableViews.contains(.git) }
    }

    /// 只在挂载面板的仓库确实不可用时回退，恢复时不重新选择 Git。
    public func reconcileRepository() {
        guard session.isLoaded else { return }
        if session.repository != nil {
            if gitUnavailable { gitUnavailable = false }
        } else if selected == .git || lastContent == .git || arrangement.comparesFiles {
            if !isPinned {
                if selected == .git { selected = .files }
                if lastContent == .git { lastContent = .files }
            }
            if !gitUnavailable { gitUnavailable = true }
        }
    }

    public var view: ProjectView { availableViews.contains(selected) ? selected : .files }

    public var effectiveArrangement: ProjectArrangement {
        if arrangement.comparesFiles && !availableViews.contains(.git) {
            return arrangement.hasTerminal ? .contentTerminal : .single
        }
        return arrangement
    }

    public var content: ProjectView { availableViews.contains(lastContent) ? lastContent : .files }
    public var previousRegion: ProjectView? {
        guard !isPinned else { return nil }
        if let previous, previous != view, availableViews.contains(previous) { return previous }
        guard arrangement != .single else { return nil }
        if arrangement == .comparison {
            return availableViews.contains(.git) ? (view == .files ? .git : .files) : nil
        }
        return view == .terminal ? content : .terminal
    }

    public func select(_ target: ProjectView) {
        guard !isPinned, availableViews.contains(target) else { return }
        if target != view {
            history.task?.cancel()
            cancelPreview()
        }
        if target == .terminal {
            if arrangement == .comparison { arrangement = .comparisonTerminal }
            terminalCollapsed = false
        }
        if target != view { previous = view }
        selected = target
        if target != .terminal { lastContent = target }
        library?.update(session.path) { $0.view = target }
        host.changed()
    }

    public func arrange(_ mode: ProjectArrangement) {
        guard !isPinned, availableLayouts.contains(mode) else { return }
        arrangement = mode
        terminalCollapsed = false
        if mode == .comparison, view == .terminal { select(content) } else { host.changed() }
    }

    private static func normalizedWidth(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return 0.55 }
        return min(0.65, max(0.35, value))
    }

    public func resizeFiles(_ fraction: Double) {
        let adjusted = Self.normalizedWidth(fraction)
        guard adjusted != fileFraction else { return }
        fileFraction = adjusted
        host.changed()
    }

    public func resizeTerminal(_ fraction: Double) {
        let adjusted = ProjectArrangement.terminalFraction(fraction)
        guard adjusted != terminalFraction else { return }
        terminalFraction = adjusted
        host.changed()
    }

    public func collapseTerminal() {
        guard arrangement.hasTerminal else { return }
        if arrangement == .comparisonTerminal {
            arrangement = .comparison
        } else {
            terminalCollapsed = true
        }
        if view == .terminal { select(content) } else { host.changed() }
    }

    public func pane(directory: String?) -> ProjectPane {
        var pane = ProjectPane(path: session.path, view: view, isPinned: isPinned, section: section, file: file, directory: directory)
        pane.arrangement = arrangement
        pane.fileFraction = fileFraction
        pane.terminalFraction = terminalFraction
        pane.terminalCollapsed = terminalCollapsed ? true : nil
        pane.previousRegion = previous
        pane.lastContent = lastContent
        return pane
    }

    public func togglePin() {
        history.task?.cancel()
        cancelPreview()
        selected = view
        arrangement = .single
        terminalCollapsed = false
        isPinned.toggle()
        host.changed()
    }

    /// 已固定为其他视图时返回 false。
    private func canShow(_ view: ProjectView) -> Bool { !isPinned || self.view == view }

    public func show(_ section: GitSection) {
        guard session.repository != nil else { return }
        guard canShow(.git) else { return host.open(ProjectPane(path: session.path, view: .git, section: section)) }
        history.task?.cancel()
        reviewSource = nil
        self.section = section
        gitList.isOpen = false
        if view != .git { select(.git) } else { host.changed() }
    }

    // MARK: 文件

    /// 当前文件的完整路径。
    public var file: String? { viewer?.path ?? savedFile }

    /// 文件视图首次显示时调用，恢复上次打开的文件。
    public func loadSavedFile() { if viewer == nil, let savedFile { openViewer(savedFile, remember: false) } }

    public func showFile(_ opening: FileOpening) {
        guard canShow(.files), opening.isCurrent(in: session.path) else { return }
        cancelPreview()
        if let viewer { viewer.accept(opening) } else { openViewer(opening.path, opening: opening) }
        revealFile(opening.path)
    }

    public func showFile(_ path: String) {
        guard canShow(.files) else { return openInNewWindow(path) }
        history.task?.cancel()
        cancelPreview()
        if let viewer { viewer.show(path) } else { openViewer(path) }
        revealFile(path)
    }

    func restoreFile(_ opening: FileOpening, entry: ReadingHistory.Entry) {
        // 文件历史来自本面板已经创建并保留的查看器。
        viewer?.accept(opening, restoring: entry)
        revealFile(opening.path)
    }

    /// 保留原查看器及其位置。预览不改变布局保存的路径、最近文件或历史。
    func previewFile(_ path: String) {
        guard canShow(.files), ProjectFiles.relative(path, in: session.path) != nil else { return }
        history.task?.cancel()
        locating?.cancel()
        treeSelection = path
        guard preview?.path != path else { return }
        preview?.close()
        preview = path == file ? nil : FileViewerModel(session: session, path: path, preview: true)
    }

    public func cancelPreview() {
        guard let preview else { return }
        preview.close()
        self.preview = nil
        treeSelection = file
        viewer?.restorePosition()
    }

    func confirmTreeSelection() {
        guard let path = treeSelection, let row = session.tree.rows.first(where: { $0.id == path }) else { return }
        if row.entry.isDirectory { session.tree.toggle(path) } else { showFile(path) }
    }

    private func revealFile(_ path: String) {
        locating?.cancel()
        treeSelection = path
        fileList.isOpen = false
        if view != .files { select(.files) } else { host.changed() }
    }

    public func openInNewWindow(_ path: String) { host.open(ProjectPane(path: session.path, view: .files, file: path)) }

    private func openViewer(_ path: String, remember: Bool = true, opening: FileOpening? = nil) {
        let viewer = FileViewerModel(session: session, path: path, remember: remember, opening: opening)
        viewer.panel = self
        viewer.onChange = { [weak self] in
            guard let self else { return }
            locating?.cancel()
            treeSelection = self.viewer?.path
            host.changed()
        }
        viewer.onConfirm = { [weak self] target in
            if let self, let viewer = self.viewer { host.confirmLink(target, viewer) }
        }
        viewer.onLocate = { [weak self] in self?.locate($0) }
        self.viewer = viewer
        if opening != nil { recordFile(viewer, visit: true) }
        savedFile = path
        treeSelection = path
    }

    public func locateCurrentFile() { if let file { locate(file) } }

    func locate(_ path: String) {
        guard canShow(.files) else { return }
        cancelPreview()
        locating?.cancel()
        select(.files)
        fileList.isOpen = true
        locating = Task {
            await session.tree.reveal(path)
            guard !Task.isCancelled else { return }
            treeSelection = path == session.path ? nil : path
            revealed = treeSelection ?? session.tree.rows.first?.id
        }
    }

    // MARK: Git

    private func makeChanges() -> ChangeViewerModel {
        let model = ChangeViewerModel(session: session)
        model.panel = self
        model.position.onScroll = { [weak self] in self?.recordChange(visit: false) }
        closers.append(model.close)
        return model
    }

    private func makeLog() -> GitLogModel {
        let model = GitLogModel(session: session)
        model.panel = self
        model.position.onScroll = { [weak self] in self?.recordLog(visit: false) }
        closers.append(model.close)
        return model
    }

    /// 顺序与提交列表一致。同一路径的暂存、未暂存条目分别导航。
    func adjacentChange(_ step: Int) -> GitFileChange? {
        guard let status = session.status, session.isTrusted else { return nil }
        let ordered = Self.reviewOrder.flatMap { visibleChanges(in: $0, status: status) }
        guard let index = ordered.firstIndex(where: { $0.id == changes.change?.id }) else {
            return step > 0 ? ordered.first : ordered.last
        }
        return ordered.indices.contains(index + step) ? ordered[index + step] : nil
    }

    /// 从项目徽标进入。状态可能在按下与松开之间刷新，始终重查实际版本。
    public func reviewChanges() {
        guard session.repository?.isTrusted == true, canShow(.git), let status = session.status else { return }
        show(.changes)
        showsCommitForm = false
        changeFilter = ""
        let last = selectedChange ?? changes.change?.id
        if let change = status.changes.first(where: { $0.id == last }) ?? Self.reviewOrder.lazy.compactMap({ area in
            status.changes.first { $0.area == area }
        }).first {
            show(change)
        } else {
            changes.statusChanged()
            selectedChange = nil
        }
    }

    public func moveInReview(_ step: Int) -> Bool {
        guard view == .git, section == .changes, reviewSource == nil, session.isTrusted else { return false }
        if let next = adjacentChange(step) { show(next) }
        return true
    }

    func show(_ change: GitFileChange) {
        guard session.isTrusted else { return }
        reviewSource = nil
        selectedChange = change.id
        gitList.isOpen = false
        if changes.change != change { changes.show(change) }
        recordChange(visit: true)
    }

    // MARK: 标题栏

    public var branch: String? { session.repository == nil ? nil : GitText.branch(session.snapshot) }

    /// 有未完成的合并或变基时的说明。
    public var pendingOperation: String? { GitText.operation(session.snapshot) }
}
