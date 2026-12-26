import AppKit
import Observation
import ProjectKit
import ReaderKit
import SwiftUI
import WorkbenchKit
import WorkspaceCore

/// 项目窗口：同一个项目的终端、文件与 Git 视图。各视图首次显示时才创建，之后切换不重建。
@MainActor
final class ProjectPanel: PanelContent {
    let model: ProjectWindowModel
    var onChange: (() -> Void)?
    private(set) var terminal: TerminalPanel?
    let container: ProjectRegions
    private let savedDirectory: String?
    private var popover: NSPopover?
    private(set) var updates = 0
    private var closed = false

    /// `terminal` 为已有的终端，用于把普通终端就地变为项目窗口。
    init(session: ProjectSession, pane: ProjectPane, library: ProjectLibrary, terminal: TerminalPanel? = nil,
         host: (ProjectPanel) -> ProjectWindowHost) {
        savedDirectory = pane.directory
        self.terminal = terminal
        let relay = Relay()
        model = ProjectWindowModel(session: session, pane: pane, library: library, host: relay.host)
        container = ProjectRegions(model: model)
        relay.target = host(self)
        container.onSizeClassChanged = { [weak self] in self?.refreshRegions() }
        terminal?.onChange = { [weak self] in self?.onChange?() }
    }

    /// 模型创建时面板尚未初始化完成，先由它转发。
    @MainActor private final class Relay {
        var target: ProjectWindowHost?
        var host: ProjectWindowHost {
            ProjectWindowHost(present: { self.target?.present($0) }, open: { self.target?.open($0) }, openTerminal: { self.target?.openTerminal($0) },
                              openExternally: { self.target?.openExternally($0) }, confirmLink: { self.target?.confirmLink($0, $1) }, changed: { self.target?.changed() })
        }
    }

    var view: NSView { container }
    var focusView: NSView { container.regions[model.view] ?? container }
    var title: String { model.session.name }
    var symbol: String { "folder" }
    var hasEnded: Bool { terminal?.hasEnded ?? false }
    var splitKind: PanelDescriptor.Kind { .terminal(directory: model.session.path) }

    var restorableKind: PanelDescriptor.Kind {
        .project(model.pane(directory: terminal?.currentDirectory ?? savedDirectory))
    }

    var closeWarning: String? {
        terminal?.closeWarning.map { "\(title)：\($0)\(container.visible.contains(.terminal) ? "" : "（终端视图当前未显示）")" }
    }

    var views: PanelViews? {
        PanelViews(available: model.availableViews, current: model.view, isPinned: model.isPinned, branch: model.branch,
                   select: { [model] in model.select($0) }, togglePin: { [model] in model.togglePin() },
                   showBranches: { [weak self] in self?.showBranches(from: $0) },
                   visible: container.visible, arrangement: model.effectiveArrangement, layouts: model.availableLayouts,
                   arrange: { [model] in model.arrange($0) })
    }

    var status: PanelStatus? {
        let session = model.session
        if let activity = session.activity { return PanelStatus(activity, action: ("取消", { session.cancelOperation() })) }
        if let notice = session.notice, notice.level != .success {
            return PanelStatus(notice.title, level: notice.level == .problem ? .problem : .attention, action: ("查看", { [weak self] in self?.showNotice() }))
        }
        if model.gitUnavailable { return PanelStatus(session.problem ?? "Git 仓库不可用，暂时隐藏 Git 区", level: .attention,
                                                    action: ("重新检查", { session.refresh() })) }
        if let operation = model.pendingOperation {
            let handle: (title: String, perform: @MainActor () -> Void) = ("处理", { [model] in model.show(.changes) })
            return PanelStatus(operation, level: .attention, action: model.view == .git ? nil : handle)
        }
        if let status = terminal?.status {
            return PanelStatus("终端" + status.text, level: status.level, action: status.action)
        }
        return nil
    }

    func activate() { update() }
    func canNavigateReading(forward: Bool) -> Bool { forward ? model.canGoForward : model.canGoBack }
    func navigateReading(forward: Bool) { if forward { model.goForward() } else { model.goBack() } }

    /// 使显示内容与模型一致，并继续关注其变化。
    func update() {
        guard !closed else { return }
        model.reconcileRepository()
        updates += 1
        let current = updates
        withObservationTracking { observeHeader() } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                // 用户操作也会直接更新，此前登记的观察随之作废，避免越积越多。
                if let self, self.updates == current { self.update() }
            }
        }
        refreshRegions()
    }

    private func refreshRegions() {
        let window = container.window
        let responder = window?.firstResponder as? NSView
        let ownsFocus = responder?.isDescendant(of: container) == true || (window != nil && responder === container.superview)
        let changing = container.focused != model.view
        container.show(make: makeView)
        if changing, ownsFocus, !container.isHiddenOrHasHiddenAncestor, let window,
           (window.firstResponder as? NSView).flatMap(container.region) != model.view {
            if !window.makeFirstResponder(focusView) { window.makeFirstResponder(container.superview) }
        }
        onChange?()
    }

    func focusEntered(_ view: NSView, byClick: Bool) {
        guard !container.updating, let id = container.region(of: view), id != model.view else { return }
        model.select(id)
        // 点到不接收键盘的按钮时，不能让上一个区域（尤其是终端）继续收键。
        if byClick, let window = container.window, (window.firstResponder as? NSView).flatMap(container.region) != id {
            window.makeFirstResponder(focusView)
        }
    }

    /// 读取标题栏用到的全部状态，以便在其变化时更新。
    private func observeHeader() {
        _ = views
        _ = model.session.isLoaded
        _ = model.session.refreshingStatus
        _ = model.session.status
        _ = model.session.isTrusted
        _ = model.canGoBack
        _ = model.canGoForward
        _ = model.content
        _ = model.terminalCollapsed
        _ = model.section
        _ = model.pendingOperation
        _ = model.session.problem
        _ = model.session.activity
        _ = model.session.notice?.title
    }

    private func makeView(_ id: ProjectView) -> NSView {
        switch id {
        case .terminal:
            if terminal == nil {
                let directory = savedDirectory.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
                let created = TerminalPanel(directory: directory ?? model.session.path)
                created.onChange = { [weak self] in self?.onChange?() }
                terminal = created
            }
            terminal!.activate()
            return terminal!.view
        case .files:
            model.loadSavedFile()
            return ProjectRegionRoot(NSHostingView(rootView: ProjectFilesView(model: model)))
        case .git:
            let region = ProjectRegionRoot(NSHostingView(rootView: ProjectGitView(model: model)))
            region.moveInReview = { [weak model] in model?.moveInReview($0) == true }
            return region
        }
    }

    func close() async {
        closed = true
        container.onSizeClassChanged = nil
        popover?.close()
        model.close()
        await terminal?.close()
    }

    // MARK: 浮层

    private func pop(_ content: some View, from anchor: NSView, at rect: NSRect) {
        popover?.close()
        let created = NSPopover()
        created.behavior = .transient
        created.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        created.contentViewController = NSHostingController(rootView: content)
        popover = created
        created.show(relativeTo: rect, of: anchor, preferredEdge: .maxY)
    }

    private func showBranches(from anchor: NSView) {
        pop(BranchMenu(model: model) { [weak self] in self?.popover?.close() }, from: anchor, at: anchor.bounds)
    }

    private func showNotice() {
        guard let notice = model.session.notice else { return }
        let view = NoticeView(notice: notice) { [weak self] in
            self?.popover?.close()
            self?.model.session.notice = nil
        }
        pop(view.padding(12).frame(width: 340), from: container, at: NSRect(x: 0, y: 0, width: container.bounds.width, height: 1))
    }

    /// 链接文字可能与目标不同，打开前展示完整地址。
    func confirm(_ target: MarkdownTarget, for viewer: FileViewerModel) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        let action: () -> Void
        switch target {
        case let .web(url):
            alert.messageText = "打开文档中的链接？"
            alert.informativeText = url.absoluteString
            action = { NSWorkspace.shared.open(url) }
        case let .file(path, anchor, _):
            alert.messageText = FileViewerModel.isImage(path) ? "显示项目之外的图片？" : "打开项目之外的文件？"
            alert.informativeText = path
            action = { viewer.confirmed(path, anchor: anchor) }
        case .anchor, .unsupported:
            alert.messageText = "无法打开此链接"
            alert.informativeText = "只支持网页、邮件和本地文件。"
            alert.beginSheetModal(for: window)
            return
        }
        alert.addButton(withTitle: "打开")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { action() } }
    }
}

/// 把项目接到工作台：打开、复用和恢复项目窗口。同一目录的窗口共用一份会话。
@MainActor
final class ProjectCoordinator {
    let library: ProjectLibrary
    let workbench: () -> WorkbenchController

    init(library: ProjectLibrary, workbench: @escaping () -> WorkbenchController) {
        self.library = library
        self.workbench = workbench
    }

    var panels: [(id: UUID, panel: ProjectPanel)] {
        workbench().layout.panels.compactMap { panel in (workbench().content(panel.id) as? ProjectPanel).map { (panel.id, $0) } }
    }

    /// 当前焦点窗口中的项目。焦点不在项目窗口时为 nil。
    var current: ProjectWindowModel? { (workbench().focusedPanel.flatMap(workbench().content) as? ProjectPanel)?.model }
    /// 当前窗口正在显示的 Markdown 文件。
    var markdown: FileViewerModel? {
        guard let current, current.view == .files, !current.isPreviewing, let viewer = current.viewer, viewer.isMarkdown else { return nil }
        return viewer
    }

    var runningOperations: [String] {
        Set(panels.map(\.panel.model.session).compactMap { session in session.activity.map { "“\(session.name)”\($0)" } }).sorted()
    }

    func makeContent(_ panel: PanelDescriptor) -> (any PanelContent)? {
        guard case let .project(pane) = panel.kind, let session = library.open(pane.path, remembers: false) else { return nil }
        return makePanel(session, pane)
    }

    private func makePanel(_ session: ProjectSession, _ pane: ProjectPane, terminal: TerminalPanel? = nil) -> ProjectPanel {
        ProjectPanel(session: session, pane: pane, library: library, terminal: terminal) { panel in
            ProjectWindowHost(
                present: { [weak self, weak panel] in if let window = panel?.view.window { self?.present($0, in: window) } },
                open: { [weak self] pane in
                    guard let desk = self?.workbench() else { return }
                    var target = pane
                    if pane.view == .files { target.file = nil }
                    let id = desk.open(.project(target))
                    if pane.view == .files, let path = pane.file { (desk.content(id) as? ProjectPanel)?.model.showFile(path) }
                },
                openTerminal: { [weak self] in _ = self?.workbench().open(.terminal(directory: $0)) },
                openExternally: { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) },
                confirmLink: { [weak panel] in panel?.confirm($0, for: $1) },
                changed: { [weak self, weak panel] in
                    panel?.update()
                    self?.workbench().scheduleSave()
                })
        }
    }

    /// 打开项目。`reuses` 为 true 且已打开时切换过去。文件夹不存在时返回 false。
    @discardableResult
    func open(_ path: String, reuses: Bool = true, inNewTab: Bool = false) -> Bool {
        guard let session = library.open(path) else { return false }
        let existing = workbench().layout.panels.first { if case let .project(pane) = $0.kind { pane.path == session.path } else { false } }
        if reuses, let existing {
            workbench().reveal(existing.id)
        } else {
            let view = library.preferredView(for: session.path)
            workbench().open(.project(ProjectPane(path: session.path, view: view)), inNewTab: inNewTab)
        }
        return true
    }

    /// 从访达打开。已显示的文件直接切换过去，否则以已打开或最近的项目为范围，都不包含时只授权所在文件夹。
    func openDocument(_ url: URL) {
        guard let real = realpath(url.path, nil) else { return }
        defer { free(real) }
        let path = String(cString: real)
        let open = panels
        if let shown = open.first(where: { $0.panel.container.visible.contains(.files) && $0.panel.model.file == path }) {
            workbench().reveal(shown.id)
            shown.panel.model.showFile(path)
            return
        }
        // 优先使用当前窗口，其次是范围最小的已打开项目。固定为其他视图的窗口不能显示文件。
        let candidates = open.filter { path.hasPrefix($0.panel.model.session.path + "/") && (!$0.panel.model.isPinned || $0.panel.model.view == .files) }
        if let target = candidates.first(where: { $0.id == workbench().focusedPanel })
            ?? candidates.max(by: { $0.panel.model.session.path.count < $1.panel.model.session.path.count }) {
            workbench().reveal(target.id)
            target.panel.model.showFile(path)
            return
        }
        let known = (open.map(\.panel.model.session.path) + library.records.map(\.path)).sorted { $0.count > $1.count }
        let project = known.first { path.hasPrefix($0 + "/") } ?? (path as NSString).deletingLastPathComponent
        let id = workbench().open(.project(ProjectPane(path: project, view: .files)))
        (workbench().content(id) as? ProjectPanel)?.model.showFile(path)
    }

    /// 选择文件夹并打开。
    func chooseFolder(inNewTab: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "打开"
        if panel.runModal() == .OK, let url = panel.url { open(url.path, inNewTab: inNewTab) }
    }

    /// 普通终端可就地变为项目窗口，正在运行的程序不受影响。
    func commands(for id: UUID) -> [(title: String, perform: @MainActor () -> Void)] {
        guard workbench().content(id) is TerminalPanel else { return [] }
        let convert: @MainActor () -> Void = { [weak self] in self?.convertToProject(id) }
        return [("作为项目打开", convert)]
    }

    func convertToProject(_ id: UUID, root: String? = nil) {
        guard let terminal = workbench().content(id) as? TerminalPanel, let directory = terminal.currentDirectory,
              let session = library.open(root ?? Self.repositoryRoot(directory) ?? directory) else { NSSound.beep(); return }
        workbench().replaceContent(id, with: makePanel(session, ProjectPane(path: session.path, directory: directory), terminal: terminal))
    }

    /// 向上查找包含 `.git` 的目录。
    static func repositoryRoot(_ directory: String) -> String? {
        var url = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL
        while url.path != "/" {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) { return url.path }
            url.deleteLastPathComponent()
        }
        return nil
    }

    private func present(_ prompt: OperationPrompt, in window: NSWindow) {
        let available = CGSize(width: window.contentLayoutRect.width - 32, height: window.contentLayoutRect.height - 40)
        presentSheet(in: window) { OperationPromptView(prompt: prompt, available: available, dismiss: $0) }
    }
}

/// 以对话框形式附在窗口上。`content` 的参数用于关闭对话框。
@MainActor func presentSheet(in window: NSWindow, _ content: (@escaping () -> Void) -> some View) {
    var sheet: NSWindow?
    let controller = NSHostingController(rootView: content { [weak window] in
        if let sheet { window?.endSheet(sheet) }
        sheet = nil
    })
    controller.sizingOptions = .preferredContentSize
    let created = NSWindow(contentViewController: controller)
    created.styleMask = [.titled]
    sheet = created
    window.beginSheet(created)
}

/// 菜单中的项目与 Git 命令，作用于当前焦点窗口。焦点不在项目窗口时停用。
@MainActor
final class ProjectCommands: NSObject, NSMenuItemValidation {
    private let coordinator: ProjectCoordinator

    init(coordinator: ProjectCoordinator) { self.coordinator = coordinator }

    private var model: ProjectWindowModel? { coordinator.current }

    @objc func openFolder(_ sender: Any?) { coordinator.chooseFolder() }
    @objc func goBack(_ sender: Any?) { model?.goBack() }
    @objc func goForward(_ sender: Any?) { model?.goForward() }
    @objc func previousRegion(_ sender: Any?) {
        if let model, let target = model.previousRegion { model.select(target) }
    }
    @objc func showTerminal(_ sender: Any?) { model?.select(.terminal) }
    @objc func showFiles(_ sender: Any?) { model?.select(.files) }
    @objc func showGit(_ sender: Any?) { model?.select(.git) }
    @objc func showCommit(_ sender: Any?) { model?.show(.changes) }
    @objc func showLog(_ sender: Any?) { model?.show(.log) }
    @objc func locateFile(_ sender: Any?) { model?.locateCurrentFile() }
    @objc func cycleMarkdown(_ sender: Any?) {
        guard let model = coordinator.markdown else { return }
        let modes = MarkdownMode.allCases
        model.mode = modes[(modes.firstIndex(of: model.mode)! + 1) % modes.count]
    }
    @objc func fetch(_ sender: Any?) { model?.actions.fetch() }
    @objc func pull(_ sender: Any?) { model?.actions.pull() }
    @objc func push(_ sender: Any?) { model?.actions.push() }
    @objc func newBranch(_ sender: Any?) { model?.actions.createBranch(from: nil) }
    @objc func refresh(_ sender: Any?) { model?.session.refresh() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(openFolder) { return true }
        guard let model else { item.state = .off; return false }
        let session = model.session
        func view(_ view: ProjectView) -> Bool {
            item.state = model.view == view ? .on : .off
            return model.availableViews.contains(view) && (!model.isPinned || model.view == view)
        }
        switch item.action {
        case #selector(goBack): return model.canGoBack
        case #selector(goForward): return model.canGoForward
        case #selector(previousRegion): return model.previousRegion != nil
        case #selector(showTerminal): return view(.terminal)
        case #selector(showFiles): return view(.files)
        case #selector(showGit): return view(.git)
        case #selector(locateFile): return model.file != nil && (!model.isPinned || model.view == .files)
        case #selector(cycleMarkdown): return coordinator.markdown != nil
        case #selector(showLog), #selector(showCommit), #selector(refresh): return session.repository != nil
        case #selector(fetch): return session.isReady && !session.snapshot.remotes.isEmpty
        case #selector(pull): return session.canStartOperation && session.snapshot.currentRef?.upstream != nil
        case #selector(push): return session.canStartOperation && !session.snapshot.remotes.isEmpty && session.snapshot.currentRef != nil
        case #selector(newBranch): return session.canStartOperation
        default: return true
        }
    }
}
