import AppKit
import ProjectKit
import ReaderKit
import SwiftUI
import WorkbenchKit
import WorkspaceCore

@MainActor
final class GitPanel: PanelContent {
    let view: NSView
    var onChange: (() -> Void)?
    let title: String
    let restorableKind: PanelDescriptor.Kind
    private let model: GitLogModel

    init(session: ProjectSession) {
        model = GitLogModel(session: session)
        title = "Git：\(session.name)"
        restorableKind = .git(project: session.path)
        view = NSHostingView(rootView: GitLogView(model: model))
    }

    func close() async { model.close() }
}

@MainActor
final class ChangesPanel: PanelContent {
    let view: NSView
    var onChange: (() -> Void)?
    let model: ChangeViewerModel
    var title: String { model.change.map { "变更：\(($0.path as NSString).lastPathComponent)" } ?? "变更：\(model.session.name)" }
    var restorableKind: PanelDescriptor.Kind { .changes(project: model.session.path) }

    init(session: ProjectSession, present: @escaping (OperationPrompt) -> Void) {
        model = ChangeViewerModel(session: session)
        view = NSHostingView(rootView: ChangeView(model: model, actions: GitActions(session: session, present: present),
                                                  openExternally: { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) }))
        model.onChange = { [weak self] in self?.onChange?() }
    }

    func close() async { model.close() }
}

@MainActor
final class FilePanel: PanelContent {
    let view: NSView
    var onChange: (() -> Void)?
    let model: FileViewerModel
    var title: String { (model.path as NSString).lastPathComponent }
    var restorableKind: PanelDescriptor.Kind { .file(project: model.session.path, path: model.path) }

    init(session: ProjectSession, path: String) {
        model = FileViewerModel(session: session, path: path)
        view = NSHostingView(rootView: FileView(model: model))
        model.onChange = { [weak self] in self?.onChange?() }
        model.onConfirm = { [weak self] in self?.confirm($0) }
    }

    /// 链接文字可能与目标不同，打开前展示完整地址。
    private func confirm(_ target: MarkdownTarget) {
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
            action = { [model] in model.confirmed(path, anchor: anchor) }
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

    func close() async { model.close() }
}

/// 把项目状态接到工作台窗口：每个窗口一个当前项目，面板按项目复用会话。
@MainActor
final class ProjectCoordinator {
    let library: ProjectLibrary
    private let workbench: () -> WorkbenchController
    private var models: [UUID: ProjectWindowModel] = [:]

    init(library: ProjectLibrary, workbench: @escaping () -> WorkbenchController) {
        self.library = library
        self.workbench = workbench
    }

    var current: ProjectWindowModel? { workbench().focusedWindow.map(model(for:)) }
    /// 当前面板显示的 Markdown 文件。
    var markdown: FileViewerModel? {
        let panel = workbench().focusedPanel.flatMap { workbench().content($0) } as? FilePanel
        return panel.flatMap { $0.model.isMarkdown ? $0.model : nil }
    }
    func directory(of window: UUID) -> String? { models[window]?.session?.path }
    func windowClosed(_ window: UUID) { models[window] = nil }

    var runningOperations: [String] {
        let sessions = models.values.compactMap(\.session)
        return Set(sessions.compactMap { session in session.activity.map { "“\(session.name)”\($0)" } }).sorted()
    }

    func model(for window: UUID) -> ProjectWindowModel {
        if let model = models[window] { return model }
        let model = ProjectWindowModel(library: library, host: ProjectWindowHost(
            present: { [unowned self] in present($0, in: window) },
            chooseFolder: { [unowned self] in chooseFolder(for: window) },
            openFile: { [unowned self] in openFile($0, path: $1, inNewPanel: $2, window: window) },
            openLog: { [unowned self] in openLog($0, window: window) },
            showChange: { [unowned self] session, change in
                let kind = PanelDescriptor.Kind.changes(project: session.path)
                let id = panel(in: window) { $0 == kind } ?? workbench().open(kind, in: window)
                workbench().ensureVisible(id)
                (workbench().content(id) as? ChangesPanel)?.model.show(change)
            },
            openTerminal: { [unowned self] in _ = workbench().open(.terminal(directory: $0), in: window) },
            currentFile: { [unowned self] in
                guard let focused = workbench().layout.window(window)?.focused else { return nil }
                return (workbench().content(focused) as? FilePanel)?.model.path
            },
            openExternally: { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) },
            projectChanged: { [unowned self] in workbench().setProject($0, window: window) }))
        models[window] = model
        // 恢复上次的项目。拖出的 Git 或文件面板则沿用面板所属的项目。
        let layout = workbench().layout.window(window)
        if let path = layout?.project ?? layout?.root.panels.compactMap(\.kind.project).first { model.open(path) }
        return model
    }

    func makeContent(_ panel: PanelDescriptor) -> (any PanelContent)? {
        guard let path = panel.kind.project, let session = library.open(path, remembers: false) else { return nil }
        switch panel.kind {
        case .git: return GitPanel(session: session)
        case .changes:
            return ChangesPanel(session: session) { [unowned self] prompt in
                if let window = workbench().layout.window(containing: panel.id) { present(prompt, in: window.id) }
            }
        case let .file(_, file): return FilePanel(session: session, path: file)
        default: return nil
        }
    }

    /// 正在使用的面板可能已显示别的文件，以面板当前内容为准。
    private func panel(in window: UUID, where matches: (PanelDescriptor.Kind) -> Bool) -> UUID? {
        workbench().layout.window(window)?.root.panels.first { panel in
            workbench().content(panel.id).map { matches($0.restorableKind) } ?? false
        }?.id
    }

    private func openLog(_ session: ProjectSession, window: UUID) {
        let kind = PanelDescriptor.Kind.git(project: session.path)
        workbench().reveal(panel(in: window) { $0 == kind } ?? workbench().open(kind, in: window))
    }

    private func openFile(_ session: ProjectSession, path: String, inNewPanel: Bool, window: UUID) {
        let existing = inNewPanel ? nil : panel(in: window) {
            if case let .file(project, _) = $0 { project == session.path } else { false }
        }
        guard let existing, let content = workbench().content(existing) as? FilePanel else {
            workbench().open(.file(project: session.path, path: path), in: window)
            return
        }
        content.model.show(path)
        workbench().ensureVisible(existing)
    }

    /// 从访达打开。已显示的文件直接切换过去，否则以已打开或最近的项目为范围，都不包含时只授权所在文件夹。
    func openDocument(_ url: URL) {
        guard let real = realpath(url.path, nil) else { return }
        defer { free(real) }
        let path = String(cString: real)
        if let shown = workbench().layout.panels.first(where: { (workbench().content($0.id) as? FilePanel)?.model.path == path }) {
            return workbench().reveal(shown.id)
        }
        let window = workbench().focusedWindow
        let known = [window.flatMap { directory(of: $0) }].compactMap { $0 } + library.records.map(\.path).sorted { $0.count > $1.count }
        let project = known.first { path.hasPrefix($0 + "/") } ?? (path as NSString).deletingLastPathComponent
        workbench().reveal(workbench().open(.file(project: project, path: path), in: window))
    }

    func chooseFolder(for window: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "打开"
        if panel.runModal() == .OK, let url = panel.url { model(for: window).open(url.path) }
    }

    private func present(_ prompt: OperationPrompt, in id: UUID) {
        guard let window = workbench().window(id) else { return }
        var sheet: NSWindow?
        let controller = NSHostingController(rootView: OperationPromptView(prompt: prompt) { [weak window] in
            if let sheet { window?.endSheet(sheet) }
            sheet = nil
        })
        controller.sizingOptions = .preferredContentSize
        let created = NSWindow(contentViewController: controller)
        created.styleMask = [.titled]
        sheet = created
        window.beginSheet(created)
    }
}

/// 菜单中的项目与 Git 命令，作用于当前窗口的项目。
@MainActor
final class ProjectCommands: NSObject, NSMenuItemValidation {
    private let coordinator: ProjectCoordinator

    init(coordinator: ProjectCoordinator) { self.coordinator = coordinator }

    private var model: ProjectWindowModel? { coordinator.current }

    @objc func openFolder(_ sender: Any?) { model?.chooseFolder() }
    @objc func showWorkbench(_ sender: Any?) { model?.mode = .workbench }
    @objc func showProject(_ sender: Any?) { model?.mode = .project }
    @objc func showCommit(_ sender: Any?) { model?.mode = .commit }
    @objc func locateFile(_ sender: Any?) { model?.locateCurrentFile() }
    @objc func cycleMarkdown(_ sender: Any?) {
        guard let model = coordinator.markdown else { return }
        let modes = MarkdownMode.allCases
        model.mode = modes[(modes.firstIndex(of: model.mode)! + 1) % modes.count]
    }
    @objc func showLog(_ sender: Any?) { model?.showLog() }
    @objc func fetch(_ sender: Any?) { model?.actions?.fetch() }
    @objc func pull(_ sender: Any?) { model?.actions?.pull() }
    @objc func push(_ sender: Any?) { model?.actions?.push() }
    @objc func newBranch(_ sender: Any?) { model?.actions?.createBranch(from: nil) }
    @objc func refresh(_ sender: Any?) { model?.session?.refresh() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let model else { return false }
        let session = model.session
        switch item.action {
        case #selector(openFolder), #selector(showWorkbench), #selector(showProject), #selector(showCommit): return true
        case #selector(locateFile): return session != nil && model.hasCurrentFile
        case #selector(cycleMarkdown): return coordinator.markdown != nil
        case #selector(showLog), #selector(refresh): return session?.repository != nil
        case #selector(fetch): return session?.isReady == true && session?.snapshot.remotes.isEmpty == false
        case #selector(pull): return session?.canStartOperation == true && session?.snapshot.currentRef?.upstream != nil
        case #selector(push): return session?.canStartOperation == true && session?.snapshot.remotes.isEmpty == false && session?.snapshot.currentRef != nil
        case #selector(newBranch): return session?.canStartOperation == true
        default: return true
        }
    }
}
