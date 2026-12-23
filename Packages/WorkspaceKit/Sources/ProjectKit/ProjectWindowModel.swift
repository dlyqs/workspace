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

    /// 用户选择的视图。仓库暂时不可用时仍保留，恢复后继续显示。
    private var selected: ProjectView
    public private(set) var isPinned: Bool
    public private(set) var section: GitSection
    public private(set) var viewer: FileViewerModel?
    private var savedFile: String?
    @ObservationIgnored private(set) lazy var changes = makeChanges()
    @ObservationIgnored private(set) lazy var log = makeLog()
    @ObservationIgnored private var closers: [() -> Void] = []

    var selectedChange: GitFileChange.ID?
    var treeSelection: String?
    /// 需要滚动到的行，界面处理后清除。
    var revealed: String?
    /// 窄窗口中临时展开列表。
    var showsList = false
    var listWidth: CGFloat = 220
    var showsBranches = false { didSet { if showsBranches { branchFilter = "" } } }
    var branchFilter = ""

    public init(session: ProjectSession, pane: ProjectPane, library: ProjectLibrary, host: ProjectWindowHost) {
        self.session = session
        self.library = library
        self.host = host
        actions = GitActions(session: session, present: host.present)
        selected = pane.view
        isPinned = pane.isPinned
        section = pane.section
        savedFile = pane.file
    }

    public func close() {
        viewer?.close()
        closers.forEach { $0() }
    }

    // MARK: 视图

    /// 由对象决定。仓库识别完成前保留用户上次选择的 Git 视图，避免启动时闪动。
    public var availableViews: [ProjectView] {
        let hasGit = session.repository != nil || (!session.isLoaded && selected == .git)
        return hasGit ? [.terminal, .files, .git] : [.terminal, .files]
    }

    public var view: ProjectView { availableViews.contains(selected) ? selected : .files }

    public func select(_ view: ProjectView) {
        guard !isPinned, availableViews.contains(view) else { return }
        selected = view
        showsList = false
        library?.update(session.path) { $0.view = view }
        host.changed()
    }

    public func togglePin() {
        selected = view
        isPinned.toggle()
        host.changed()
    }

    /// 已固定为其他视图时返回 false。
    private func canShow(_ view: ProjectView) -> Bool { !isPinned || self.view == view }

    public func show(_ section: GitSection) {
        guard session.repository != nil else { return }
        guard canShow(.git) else { return host.open(ProjectPane(path: session.path, view: .git, section: section)) }
        self.section = section
        showsList = false
        if view != .git { select(.git) } else { host.changed() }
    }

    // MARK: 文件

    /// 当前文件的完整路径。
    public var file: String? { viewer?.path ?? savedFile }

    /// 文件视图首次显示时调用，恢复上次打开的文件。
    public func loadSavedFile() { if viewer == nil, let savedFile { openViewer(savedFile) } }

    public func showFile(_ path: String) {
        guard canShow(.files) else { return openInNewWindow(path) }
        if let viewer { viewer.show(path) } else { openViewer(path) }
        treeSelection = path
        showsList = false
        if view != .files { select(.files) } else { host.changed() }
    }

    public func openInNewWindow(_ path: String) { host.open(ProjectPane(path: session.path, view: .files, file: path)) }

    private func openViewer(_ path: String) {
        let viewer = FileViewerModel(session: session, path: path)
        viewer.onChange = { [weak self] in
            guard let self else { return }
            treeSelection = self.viewer?.path
            host.changed()
        }
        viewer.onConfirm = { [weak self] target in
            if let self, let viewer = self.viewer { host.confirmLink(target, viewer) }
        }
        viewer.onLocate = { [weak self] in self?.locate($0) }
        self.viewer = viewer
        savedFile = path
        treeSelection = path
    }

    public func locateCurrentFile() { if let file { locate(file) } }

    private func locate(_ path: String) {
        guard canShow(.files) else { return }
        select(.files)
        showsList = true
        Task {
            await session.tree.reveal(path)
            treeSelection = path
            revealed = path
        }
    }

    // MARK: Git

    private func makeChanges() -> ChangeViewerModel {
        let model = ChangeViewerModel(session: session)
        closers.append(model.close)
        return model
    }

    private func makeLog() -> GitLogModel {
        let model = GitLogModel(session: session)
        closers.append(model.close)
        return model
    }

    func show(_ change: GitFileChange) {
        selectedChange = change.id
        showsList = false
        changes.show(change)
    }

    // MARK: 标题栏

    public var branch: String? { session.repository == nil ? nil : GitText.branch(session.snapshot) }

    /// 有未完成的合并或变基时的说明。
    public var pendingOperation: String? { GitText.operation(session.snapshot) }
}
