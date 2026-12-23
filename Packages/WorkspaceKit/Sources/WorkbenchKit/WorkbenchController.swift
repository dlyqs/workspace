import AppKit
import WorkspaceCore

/// 工作台的唯一协调者：修改布局、维护面板内容，并让窗口与布局保持一致。
@MainActor
public final class WorkbenchController: NSObject, NSMenuItemValidation, NSToolbarItemValidation {
    public private(set) var layout = WorkspaceLayout()
    private let file: JSONFile<WorkspaceLayout>
    private let showsWindows: Bool
    private let makeContent: (PanelDescriptor) -> any PanelContent
    private let makeSidebar: (UUID) -> NSView
    private let makeToolbarView: ((UUID) -> NSView)?
    /// 从非终端面板新建终端时使用的目录。
    public var defaultDirectory: ((_ window: UUID) -> String?)?
    public var onWindowClosed: ((UUID) -> Void)?
    private var panels: [UUID: PanelView] = [:]
    private var windows: [UUID: WorkbenchWindow] = [:]
    private var activeWindow: UUID?
    private var saveTask: Task<Void, Never>?
    private var isApplying = false

    /// `showsWindows` 为 false 时窗口只存在于内存中，供无界面测试使用。
    public init(file: JSONFile<WorkspaceLayout>, showsWindows: Bool = true,
                makeContent: @escaping (PanelDescriptor) -> any PanelContent, makeSidebar: @escaping (UUID) -> NSView,
                makeToolbarView: ((UUID) -> NSView)? = nil) {
        self.file = file
        self.showsWindows = showsWindows
        self.makeContent = makeContent
        self.makeSidebar = makeSidebar
        self.makeToolbarView = makeToolbarView
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    // MARK: 打开与恢复

    /// 恢复上次布局。只重建本地 shell，SSH 等待用户点击。
    public func restore() {
        if case let .loaded(saved) = file.load() { layout = saved.validated() }
        if layout.windows.isEmpty { layout.openWindow(PanelDescriptor(kind: .terminal(directory: nil))) }
        activeWindow = layout.windows.last?.id
        apply()
    }

    public var hasWindows: Bool { !layout.windows.isEmpty }
    public func content(_ id: UUID) -> (any PanelContent)? { panels[id]?.content }
    public var focusedPanel: UUID? { currentWindow?.focused }

    public var focusedWindow: UUID? { currentWindow?.id }
    public func window(_ id: UUID) -> NSWindow? { windows[id]?.window }
    public func setProject(_ path: String?, window: UUID) { layout.setProject(path, window: window); scheduleSave() }

    /// 其他面板处于放大状态时先还原。不改变焦点。
    public func ensureVisible(_ id: UUID) {
        guard let window = layout.window(containing: id), let zoomed = window.zoomed, zoomed != id else { return }
        layout.toggleZoom(zoomed)
        apply()
    }

    private var currentWindow: WindowLayout? {
        activeWindow.flatMap { layout.window($0) } ?? layout.windows.last
    }

    /// 打开面板。优先放在当前面板右侧，其次下方，空间不足则新建窗口。
    @discardableResult
    public func open(_ kind: PanelDescriptor.Kind, in window: UUID? = nil) -> UUID {
        if let window, layout.window(window) != nil { activeWindow = window }
        let panel = PanelDescriptor(kind: kind)
        if let target = focusedPanel, let edge = [Edge.right, .bottom].first(where: { canSplit(target, $0) }) {
            layout.insert(panel, at: edge, of: target)
        } else {
            activeWindow = layout.openWindow(panel)
        }
        apply()
        return panel.id
    }

    public func reveal(_ id: UUID) {
        guard let window = layout.window(containing: id) else { return }
        layout.focus(id)
        activeWindow = window.id
        apply()
        if showsWindows { windows[window.id]?.window?.makeKeyAndOrderFront(nil) }
    }

    public func openWindow(_ kind: PanelDescriptor.Kind) {
        activeWindow = layout.openWindow(PanelDescriptor(kind: kind))
        apply()
    }

    public func split(_ edge: Edge) {
        guard let target = focusedPanel, canSplit(target, edge) else { NSSound.beep(); return }
        layout.insert(PanelDescriptor(kind: .terminal(directory: directory(of: target))), at: edge, of: target)
        apply()
    }

    private func canSplit(_ panel: UUID, _ edge: Edge) -> Bool {
        guard let size = panels[panel]?.frame.size else { return false }
        return edge.axis == .horizontal
            ? size.width >= PanelMetrics.minimumSize.width * 2 + PanelMetrics.divider
            : size.height >= PanelMetrics.minimumSize.height * 2 + PanelMetrics.divider
    }

    private func directory(of panel: UUID) -> String? {
        if case let .terminal(directory)? = panels[panel]?.content.restorableKind { return directory }
        return layout.window(containing: panel).flatMap { defaultDirectory?($0.id) }
    }

    // MARK: 移动与焦点

    public func move(_ panel: UUID, to edge: Edge, of target: UUID) {
        layout.move(panel, to: edge, of: target)
        activeWindow = layout.window(containing: panel)?.id
        apply()
    }

    public func moveToNewWindow(_ panel: UUID) {
        guard let window = layout.moveToNewWindow(panel) else { return }
        activeWindow = window
        apply()
    }

    public func focus(toward edge: Edge) {
        guard let current = focusedPanel, let next = layout.neighbor(of: current, toward: edge) else { return }
        layout.focus(next)
        apply()
    }

    func focusChanged(_ panel: UUID) {
        guard !isApplying, layout.window(containing: panel)?.focused != panel else { return }
        layout.focus(panel)
        apply()
    }

    func windowBecameKey(_ id: UUID) { activeWindow = id }
    func fractionsChanged(_ fractions: [Double], split: UUID) { layout.setFractions(fractions, split: split); scheduleSave() }
    func frameChanged(_ frame: CGRect, window: UUID) { layout.setFrame(frame, window: window); scheduleSave() }
    func sidebarChanged(window: UUID, collapsed: Bool) {
        guard !isApplying else { return }
        layout.setSidebarCollapsed(collapsed, window: window)
        scheduleSave()
    }

    // MARK: 关闭

    public func requestClose(_ panel: UUID) {
        guard let window = layout.window(containing: panel) else { return }
        confirm([panel], in: window.id, title: "关闭此面板？") { [weak self] in self?.close(panel) }
    }

    func requestCloseWindow(_ id: UUID) {
        guard let window = layout.window(id) else { return }
        let ids = window.root.panels.map(\.id)
        confirm(ids, in: id, title: "关闭此窗口？") { [weak self] in ids.forEach { self?.close($0) } }
    }

    public func close(_ panel: UUID) {
        guard let view = panels.removeValue(forKey: panel) else { return }
        layout.remove(panel)
        apply()
        Task { await view.content.close() }
    }

    private func confirm(_ ids: [UUID], in window: UUID, title: String, then action: @escaping () -> Void) {
        let warnings = ids.compactMap { panels[$0]?.content.closeWarning }
        guard !warnings.isEmpty, showsWindows, let window = windows[window]?.window else { return action() }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = warnings.joined(separator: "\n") + "\n关闭后这些程序将结束。"
        alert.addButton(withTitle: "关闭")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { action() } }
    }

    public var closeWarnings: [String] { layout.panels.compactMap { panels[$0.id]?.content.closeWarning } }

    /// 退出前保存布局并回收全部子进程。
    public func shutdown() async {
        saveNow()
        let closing = panels.values.map { view in Task { await view.content.close() } }
        for task in closing { await task.value }
    }

    // MARK: 呈现

    private func apply() {
        isApplying = true
        defer { isApplying = false; scheduleSave() }
        for panel in layout.panels where panels[panel.id] == nil {
            let content = makeContent(panel)
            let view = PanelView(panelID: panel.id, content: content)
            view.onClose = { [weak self] in self?.requestClose(panel.id) }
            view.onDrop = { [weak self] in self?.move($0, to: $1, of: panel.id) }
            view.onZoom = { [weak self] in self?.layout.toggleZoom(panel.id); self?.apply() }
            content.onChange = { [weak self] in self?.contentChanged(panel.id) }
            panels[panel.id] = view
            // 先登记再启动，启动过程中的状态变化才能找到面板。
            content.activate()
        }
        let ids = Set(layout.windows.map(\.id))
        for window in layout.windows {
            let controller = windows[window.id] ?? WorkbenchWindow(layout: window, workbench: self, sidebar: makeSidebar(window.id), toolbarView: makeToolbarView?(window.id))
            let isNew = windows.updateValue(controller, forKey: window.id) == nil
            controller.render(window) { panels[$0] }
            if isNew, showsWindows { controller.showWindow(nil) }
        }
        for (id, controller) in windows where !ids.contains(id) {
            windows[id] = nil
            controller.window?.delegate = nil
            controller.close()
            onWindowClosed?(id)
        }
        if let activeWindow, !ids.contains(activeWindow) { self.activeWindow = layout.windows.last?.id }
    }

    private func contentChanged(_ id: UUID) {
        guard let view = panels[id] else { return }
        view.refresh()
        if let window = layout.window(containing: id), window.focused == id {
            windows[window.id]?.window?.title = view.content.title
        }
    }

    @objc private func systemDidWake() { panels.values.forEach { $0.content.systemDidWake() } }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        for (id, view) in panels { layout.updatePanel(id, kind: view.content.restorableKind) }
        try? file.save(layout)
    }

    // MARK: 菜单与工具栏

    @objc public func newTerminal(_ sender: Any?) { open(.terminal(directory: focusedPanel.flatMap { directory(of: $0) })) }
    @objc public func newWindow(_ sender: Any?) { openWindow(.terminal(directory: nil)) }
    @objc public func splitRight(_ sender: Any?) { split(.right) }
    @objc public func splitDown(_ sender: Any?) { split(.bottom) }
    @objc public func splitLeft(_ sender: Any?) { split(.left) }
    @objc public func splitUp(_ sender: Any?) { split(.top) }
    @objc public func focusLeft(_ sender: Any?) { focus(toward: .left) }
    @objc public func focusRight(_ sender: Any?) { focus(toward: .right) }
    @objc public func focusUp(_ sender: Any?) { focus(toward: .top) }
    @objc public func focusDown(_ sender: Any?) { focus(toward: .bottom) }
    @objc public func closePanel(_ sender: Any?) { if let id = focusedPanel { requestClose(id) } }
    @objc public func detachPanel(_ sender: Any?) { if let id = focusedPanel { moveToNewWindow(id) } }
    @objc public func toggleZoom(_ sender: Any?) {
        guard let id = focusedPanel else { return }
        layout.toggleZoom(id)
        apply()
    }
    @objc public func equalizePanels(_ sender: Any?) {
        guard let window = currentWindow else { return }
        layout.equalize(window: window.id)
        apply()
    }
    @objc public func toggleSidebar(_ sender: Any?) { currentWindow.flatMap { windows[$0.id] }?.toggleSidebar() }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action.map(isEnabled) ?? true }
    public func validateToolbarItem(_ item: NSToolbarItem) -> Bool { item.action.map(isEnabled) ?? true }

    private func isEnabled(_ action: Selector) -> Bool {
        let panelCount = currentWindow?.root.panels.count ?? 0
        func canSplitFocused(_ edge: Edge) -> Bool { focusedPanel.map { canSplit($0, edge) } ?? false }
        switch action {
        case #selector(newTerminal), #selector(newWindow): return true
        case #selector(splitRight), #selector(splitLeft): return canSplitFocused(.right)
        case #selector(splitDown), #selector(splitUp): return canSplitFocused(.bottom)
        case #selector(toggleZoom), #selector(equalizePanels), #selector(detachPanel): return panelCount > 1
        default: return panelCount > 0
        }
    }
}
