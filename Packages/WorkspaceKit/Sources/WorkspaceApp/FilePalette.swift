import AppKit
import ProjectKit
import SwiftUI
import WorkbenchKit
import WorkspaceCore

extension ProjectCoordinator {
    enum FileDestination: Equatable {
        case current(UUID), existing(UUID, String), newPanel(WorkspaceCore.Edge), newTab

        var title: String {
            switch self {
            case .current: "在本面板打开"
            case let .existing(_, name): "切到本标签的文件面板 · " + name
            case let .newPanel(edge): edge == .right ? "在右侧新建文件面板" : "在下方新建文件面板"
            case .newTab: "在新标签页打开"
            }
        }
    }

    func fileDestination(_ id: UUID, newTab: Bool = false) -> FileDestination? {
        let desk = workbench()
        guard let source = desk.content(id) as? ProjectPanel, let tab = desk.layout.tab(containing: id) else { return nil }
        if newTab { return .newTab }
        if !source.model.isPinned || source.model.view == .files { return .current(id) }
        for other in desk.recentPanels + tab.panels.map(\.id) where other != id && tab.contains(other) {
            guard let sibling = desk.content(other) as? ProjectPanel, sibling.model.session === source.model.session,
                  sibling.container.visible.contains(.files) || (!sibling.model.isPinned &&
                    (sibling.model.viewer != nil || sibling.model.arrangement.comparesFiles ||
                     (sibling.model.arrangement.hasTerminal && sibling.model.content == .files))) else { continue }
            return .existing(other, sibling.model.file.map { ($0 as NSString).lastPathComponent } ?? sibling.title)
        }
        return desk.nextPanelEdge.map(FileDestination.newPanel) ?? .newTab
    }

    func open(_ file: FileOpening, at target: FileDestination) {
        let desk = workbench()
        guard let root = current?.session.path, file.isCurrent(in: root) else { return }
        let id: UUID
        switch target {
        case let .current(panel): id = panel
        case let .existing(panel, _):
            desk.reveal(panel)
            id = panel
        case .newPanel, .newTab:
            id = desk.open(.project(ProjectPane(path: root, view: .files)), inNewTab: target == .newTab)
        }
        guard let panel = desk.content(id) as? ProjectPanel else { return }
        panel.model.showFile(file)
        panel.view.window?.makeFirstResponder(panel.focusView)
    }

    func searchTitle(_ session: ProjectSession) -> String {
        let roots = workbench().layout.panels.compactMap { panel -> String? in
            if case let .project(pane) = panel.kind { return pane.path }
            return nil
        } + library.records.map(\.path)
        let duplicate = roots.contains { $0 != session.path && ($0 as NSString).lastPathComponent == session.name }
        return duplicate ? session.path.split(separator: "/").suffix(2).joined(separator: "/") : session.name
    }
}

@MainActor @Observable final class FileFeedback {
    var message: String?
    var destination = ""
    var confirmingClear = false
}

/// 只在确认成功后才切换面板。父窗口的响应者、选区和布局在匹配期间保持不动。
@MainActor final class FilePalette: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let projects: ProjectCoordinator
    private let feedback = FileFeedback()
    private(set) var panel: PalettePanel?
    private(set) var model: FileSearch?
    private(set) var textSearch: TextSearch?
    private weak var attached: ProjectWindowModel?
    private var findingText = false
    private(set) var proposedRoot: String?
    private var origin: (window: UUID, tab: UUID, panel: UUID)?
    private weak var parent: NSWindow?
    private let queryEditor = PaletteEditor()

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        queryEditor.forField(client, in: sender)
    }
    private weak var source: (any PanelContent)?
    private weak var responder: NSResponder?
    private var request: Task<Void, Never>?
    private var field: NSTextField?
    private var presents = false

    init(projects: ProjectCoordinator) { self.projects = projects }

    func toggle(_ id: UUID, text: Bool = false) {
        if panel != nil {
            let same = findingText == text
            close()
            if same { return }
        }
        guard let panel = make(id, text: text) else { return }
        presents = true
        panel.present(over: parent)
    }

    /// 无界面检查同样经过此入口，只略过 orderFront。
    func make(_ id: UUID, text: Bool = false, seed: TextQuery? = nil) -> PalettePanel? {
        if panel == nil, textSearch != nil {
            if text && valid && origin?.panel == id {
                cancelRequest()
                attached?.textSearch = nil
                attached = nil
            } else { close(restore: false) }
        }
        let desk = projects.workbench()
        guard panel == nil, desk.focusedPanel == id, let source = desk.content(id),
              let window = desk.focusedWindow, let parent = desk.window(window), parent.attachedSheet == nil,
              let tab = desk.layout.tab(containing: id), source.view.window === parent else { return nil }
        let created: PalettePanel
        findingText = text
        if let project = source as? ProjectPanel {
            let session = project.model.session
            let title = (text ? "查找正文 · " : "查找文件 · ") + projects.searchTitle(session)
            feedback.destination = projects.fileDestination(id)?.title ?? ""
            feedback.message = nil
            let field = NSTextField()
            field.delegate = self
            let list: NSView
            if text {
                let search = textSearch ?? TextSearch(session: session)
                textSearch = search
                search.onChange = { [weak self] in self?.cancelRequest() }
                search.dismiss = { [weak self] in self?.close() }
                search.showResults = { [weak self] in self?.reopen() }
                search.openSelected = { [weak self] in self?.confirmText() }
                if let seed { search.query = seed }
                created = PalettePanel(title: title, size: NSSize(width: 700, height: 548))
                field.placeholderString = "查找项目中的文字"
                field.stringValue = search.query.term
                let host = NSHostingView(rootView: TextResults(model: search, feedback: feedback))
                host.sizingOptions = []
                host.safeAreaRegions = []
                list = host
            } else {
                let search = FileSearch(session: session)
                model = search
                search.onChange = { [weak self] in self?.cancelRequest() }
                created = PalettePanel(title: title, size: NSSize(width: 600, height: 440))
                field.placeholderString = "文件名、相对路径或 文件名:行号"
                let host = NSHostingView(rootView: FileResults(model: search, feedback: feedback,
                    switchToText: { [weak self] in self?.switchToText() },
                    confirm: { [weak self] in self?.confirm($0, newTab: $1) }))
                host.sizingOptions = []
                host.safeAreaRegions = []
                list = host
            }
            field.font = .systemFont(ofSize: 18)
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.cell?.usesSingleLineMode = true
            field.cell?.isScrollable = true
            field.setAccessibilityLabel(title)
            let heading = NSTextField(labelWithString: title)
            heading.font = .systemFont(ofSize: 12, weight: .semibold)
            heading.textColor = .secondaryLabelColor
            heading.lineBreakMode = .byTruncatingMiddle
            heading.toolTip = session.path
            let content = NSVisualEffectView()
            content.material = .popover
            content.state = .active
            for view in [heading, field, list] as [NSView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                content.addSubview(view)
            }
            NSLayoutConstraint.activate([
                heading.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
                heading.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
                heading.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
                field.leadingAnchor.constraint(equalTo: heading.leadingAnchor), field.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
                field.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
                list.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12),
                list.leadingAnchor.constraint(equalTo: content.leadingAnchor), list.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                list.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
            created.contentView = content
            created.initialFirstResponder = field
            self.field = field
        } else if let terminal = source as? TerminalPanel, let directory = terminal.currentDirectory {
            let root = ProjectCoordinator.repositoryRoot(directory) ?? directory
            proposedRoot = root
            created = PalettePanel(title: "作为项目打开后查找", size: NSSize(width: 480, height: 174))
            let content = NSHostingView(rootView: VStack(alignment: .leading, spacing: 12) {
                Text("作为项目打开后查找").font(.headline)
                Text("保留当前终端，查找范围为以下目录").foregroundStyle(.secondary)
                Text(root).lineLimit(2).truncationMode(.middle).help(root)
                HStack {
                    Spacer()
                    Button("取消") { [weak self] in self?.close() }.keyboardShortcut(.cancelAction)
                    Button("作为项目打开后查找") { [weak self] in self?.convert() }.keyboardShortcut(.defaultAction)
                }
            }.padding(18))
            content.sizingOptions = []
            content.safeAreaRegions = []
            created.contentView = content
        } else { return nil }
        origin = (window, tab.id, id)
        self.source = source
        self.parent = parent
        responder = parent.firstResponder
        panel = created
        created.delegate = self
        created.onKeyEquivalent = { [weak self] in self?.key($0) ?? false }
        return created
    }

    private var valid: Bool {
        guard let origin, let parent, let source else { return false }
        let desk = projects.workbench()
        return desk.focusedWindow == origin.window && desk.window(origin.window) === parent &&
            desk.layout.window(origin.window)?.activeTab == origin.tab && desk.focusedPanel == origin.panel &&
            desk.content(origin.panel) === source && source.view.window === parent && parent.attachedSheet == nil &&
            (panel == nil || parent.firstResponder === responder) &&
            (model == nil || projects.current?.session === model?.session) &&
            (textSearch == nil || projects.current?.session === textSearch?.session)
    }

    func checkOrigin() {
        guard let origin else { return }
        guard valid else { return close(restore: false) }
        feedback.destination = projects.fileDestination(origin.panel)?.title ?? ""
    }

    func convert() {
        guard valid, let id = origin?.panel, let root = proposedRoot else { return close(restore: false) }
        let display = presents, text = findingText
        close()
        projects.convertToProject(id, root: root)
        guard projects.workbench().content(id) is ProjectPanel else { return }
        if display { toggle(id, text: text) } else { _ = make(id, text: text) }
    }

    func switchToText() {
        guard valid, let id = origin?.panel, let model, !model.searching, !model.query.isEmpty,
              model.results.isEmpty, (field?.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        var seed = TextQuery()
        seed.term = model.query
        seed.includeIgnored = model.includeIgnored
        let display = presents
        close()
        if let created = make(id, text: true, seed: seed), display {
            presents = true
            created.present(over: parent)
        }
    }

    private func reopen() {
        guard valid, let id = origin?.panel, panel == nil else { return }
        if let created = make(id, text: true), presents { created.present(over: parent) }
    }

    private func cancelRequest() {
        request?.cancel()
        request = nil
        feedback.message = nil
        feedback.confirmingClear = false
    }

    func confirm(_ item: FileMatch, newTab: Bool = false) {
        guard let model else { return }
        prepare(root: model.session.path, newTab: newTab) { try FileOpening.prepare(item, root: $0) }
    }

    func confirmText() {
        guard let textSearch, let hit = textSearch.selected else { return }
        let query = textSearch.query
        prepare(root: textSearch.session.path, newTab: false) { try hit.prepare(root: $0, query: query) }
    }

    private func prepare(root: String, newTab: Bool, read: @escaping @Sendable (String) throws -> FileOpening) {
        guard valid, let id = origin?.panel, let target = projects.fileDestination(id, newTab: newTab) else {
            return close(restore: false)
        }
        guard newTab || feedback.destination == target.title else {
            feedback.destination = target.title
            feedback.message = "打开位置已改变，请再次确认"
            return
        }
        cancelRequest()
        feedback.message = "正在读取文件…"
        let originalFile = projects.current?.file
        request = Task { [weak self] in
            let load = Task.detached(priority: .userInitiated) { try read(root) }
            let result = await withTaskCancellationHandler { await load.result } onCancel: { load.cancel() }
            guard let self, !Task.isCancelled else { return }
            guard valid else { return close(restore: false) }
            if panel == nil && (projects.current?.view != .files || projects.current?.file != originalFile) { return }
            guard projects.fileDestination(id, newTab: newTab) == target else {
                checkOrigin()
                feedback.message = "打开位置已改变，请再次确认"
                return
            }
            switch result {
            case let .success(file):
                guard file.isCurrent(in: root) else { return report("读取期间文件已改变，请重试") }
                if let textSearch {
                    show(file, at: target, keeping: textSearch)
                } else {
                    close()
                    projects.open(file, at: target)
                }
            case let .failure(error): report(error.localizedDescription)
            }
        }
    }

    private func report(_ message: String) {
        feedback.message = message
        if panel == nil { textSearch?.notice = message }
        panel?.announce(message)
    }

    /// 确认后收起浮层。固定面板可能改用另一个文件面板，后续导航只跟随实际落点。
    private func show(_ file: FileOpening, at target: ProjectCoordinator.FileDestination, keeping search: TextSearch) {
        hide(restore: true)
        origin = nil
        projects.open(file, at: target)
        let desk = projects.workbench()
        guard let window = desk.focusedWindow, let id = desk.focusedPanel, let tab = desk.layout.tab(containing: id),
              let project = desk.content(id) as? ProjectPanel, project.model.session === search.session,
              project.model.file == file.path else { return close(restore: false) }
        source = project
        parent = desk.window(window)
        origin = (window, tab.id, id)
        attached = project.model
        project.model.textSearch = search
        feedback.destination = projects.fileDestination(id)?.title ?? ""
        feedback.message = nil
        search.notice = file.line != search.selected?.line ? "文件已改变，已重新定位到第 \(file.line ?? 1) 行" : nil
    }

    private func hide(restore: Bool) {
        guard let closing = panel else { return }
        let returnFocus = restore && closing.isKeyWindow && valid
        panel = nil
        field = nil
        queryEditor.finish(in: closing)
        closing.delegate = nil
        closing.close()
        if returnFocus { parent?.makeKey() }
    }

    func close(restore: Bool = true) {
        hide(restore: restore)
        cancelRequest()
        model?.close()
        model = nil
        attached?.textSearch = nil
        attached = nil
        textSearch?.close()
        textSearch = nil
        origin = nil
        proposedRoot = nil
        presents = false
        findingText = false
    }

    func windowDidResignKey(_ notification: Notification) { close(restore: false) }
    func controlTextDidChange(_ notification: Notification) {
        if let field, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            model?.query = field.stringValue
            textSearch?.query.term = field.stringValue
        }
    }

    private func key(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "w" {
            close()
            return true
        }
        guard (panel?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        if event.keyCode == 53 { close(); return true }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        guard flags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if flags == .command && ["\r", "\u{3}"].contains(key) {
            if let item = model?.selected { confirm(item, newTab: true) }
            return true
        }
        guard !["x", "c", "v", "a", "z", "q", "h"].contains(key) else { return false }
        if key == "f", flags == [.shift, .command], let model, !model.searching, model.results.isEmpty, !model.query.isEmpty {
            switchToText()
            return true
        }
        let same = findingText ? key == "f" && flags == [.shift, .command] : key == "o" && flags == [.option, .command]
        close()
        return same
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if let textSearch {
            switch command {
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
                textSearch.move(command == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
                if let hit = textSearch.selected { panel?.announce(hit.label) }
            case #selector(NSResponder.insertNewline(_:)): confirmText()
            case #selector(NSResponder.cancelOperation(_:)): close()
            default: return false
            }
            return true
        }
        guard let model else { return false }
        switch command {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            model.move(command == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
            if let item = model.selected { panel?.announce(item.spokenLabel) }
        case #selector(NSResponder.insertNewline(_:)):
            if let item = model.selected { confirm(item) }
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }
}

extension FileMatch {
    var spokenLabel: String { path + (line.map { "，第 \($0) 行" } ?? "") }
}

private struct FileResults: View {
    @Bindable var model: FileSearch
    let feedback: FileFeedback
    let switchToText: () -> Void
    let confirm: (FileMatch, Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Text(model.status).foregroundStyle(.secondary).lineLimit(2).help(model.status)
                Spacer()
                if model.isRecent {
                    Button("清空最近") { feedback.confirmingClear = true }
                        .help("只清空此项目的最近文件记录")
                }
                Button("刷新") { model.retry() }
                Toggle("包含已忽略", isOn: $model.includeIgnored)
                    .help("默认跳过依赖与构建目录，可信 Git 项目还排除忽略项。勾选后遍历项目，始终排除 .git、链接与非普通文件。")
            }.font(.callout).controlSize(.small).padding(.horizontal, 14).padding(.vertical, 8)
            if feedback.confirmingClear && model.isRecent {
                HStack {
                    Text("清空“\(model.session.name)”的最近文件记录？磁盘文件不受影响。")
                    Spacer()
                    Button("取消") { feedback.confirmingClear = false }
                    Button("清空", role: .destructive) {
                        feedback.confirmingClear = false
                        model.remove()
                    }
                }.font(.callout).padding(.horizontal, 14).padding(.bottom, 8)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if !model.searching, model.results.isEmpty, !model.query.isEmpty {
                            Button("用当前文字查找项目正文  ⇧⌘F", action: switchToText).padding(.top, 20)
                        }
                        ForEach(model.results) { item in row(item).id(item.id) }
                        if model.hasMore { Button("显示更多") { model.showMore() } }
                    }.padding(.horizontal, 8)
                }.onChange(of: model.selected?.id) { _, id in if let id { proxy.scrollTo(id) } }
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                if let message = feedback.message { Text(message).font(.callout).foregroundStyle(.primary) }
                Text("↑↓ 选择　↩ " + feedback.destination + "　⌘↩ 新标签页　Esc 取消")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 10)
        }
    }

    private func row(_ item: FileMatch) -> some View {
        let selected = item == model.selected, missing = model.missing.contains(item.path)
        return HStack {
            Button { confirm(item, NSEvent.modifierFlags.contains(.command)) } label: {
                HStack(spacing: 8) {
                    Image(systemName: missing ? "exclamationmark.triangle" : "doc").foregroundStyle(.secondary)
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    if let line = item.line { Text("第 \(line) 行").font(.callout).foregroundStyle(.secondary) }
                    Spacer(minLength: 8)
                    Text(item.path).lineLimit(1).truncationMode(.middle).font(.callout).foregroundStyle(.secondary)
                }.contentShape(.rect)
            }.buttonStyle(.plain).disabled(missing)
                .accessibilityLabel(item.spokenLabel + (missing ? "，已移走或不可访问" : ""))
                .accessibilityAddTraits(selected ? .isSelected : [])
            if missing { Button("已失效 · 移除") { model.remove(item.path) }.controlSize(.small) }
        }
        .padding(.horizontal, 8).frame(height: 32)
        .modifier(SearchSelection(selected: selected))
        .help(item.path)
    }
}
