import AppKit
import WorkspaceCore

/// 工作台的唯一协调者：修改布局、维护面板内容，并让窗口与布局保持一致。
@MainActor
public final class WorkbenchController: NSObject, NSMenuItemValidation {
    public private(set) var layout = WorkspaceLayout()
    private let store: LayoutStore
    private let showsWindows: Bool
    private let makeContent: (PanelDescriptor) -> any PanelContent
    /// 空标签页中显示的打开入口。
    public var makeEmptyTab: (() -> NSView)?
    /// 尚未创建内容的面板名称，例如后台标签页中的服务器。
    public var describe: ((PanelDescriptor.Kind) -> String)?
    /// 标题栏菜单中的附加命令。
    public var panelCommands: ((UUID) -> [(title: String, perform: @MainActor () -> Void)])?
    /// “搜索并打开”，参数为当前 macOS 窗口。
    public var showSearch: ((NSWindow?) -> Void)?
    /// 布局每次变化后调用。
    public var onLayoutChange: (() -> Void)?
    private var panels: [UUID: PanelView] = [:]
    private var windows: [UUID: WorkbenchWindow] = [:]
    private var activeWindow: UUID?
    private var saveTask: Task<Void, Never>?
    private var isApplying = false
    /// 程序已结束的面板，以及因此需要提醒的后台标签页。
    private var ended: Set<UUID> = []
    private var marks: Set<UUID> = []
    /// 拖动面板开始时各 macOS 窗口的当前标签页，取消时还原。
    private var tabsBeforeDrag: [UUID: UUID]?

    /// `showsWindows` 为 false 时窗口只存在于内存中，供无界面测试使用。
    public init(store: LayoutStore, showsWindows: Bool = true,
                makeContent: @escaping (PanelDescriptor) -> any PanelContent) {
        self.store = store
        self.showsWindows = showsWindows
        self.makeContent = makeContent
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    // MARK: 打开与恢复

    /// 恢复上次布局。只重建本地 shell，SSH 等待用户点击。
    public func restore() {
        if let saved = store.load() { layout = saved }
        if layout.windows.isEmpty { layout.openWindow(PanelDescriptor(kind: .terminal(directory: nil))) }
        activeWindow = layout.windows.last?.id
        apply()
    }

    public var hasWindows: Bool { !layout.windows.isEmpty }
    /// 从未显示过的面板没有内容。
    public func content(_ id: UUID) -> (any PanelContent)? { panels[id]?.content }
    public var contents: [any PanelContent] { layout.panels.compactMap { content($0.id) } }
    public var focusedPanel: UUID? { currentWindow?.active.focused }

    public var focusedWindow: UUID? { currentWindow?.id }
    public func window(_ id: UUID) -> NSWindow? { windows[id]?.window }

    private var currentWindow: WindowLayout? {
        activeWindow.flatMap { layout.window($0) } ?? layout.windows.last
    }

    /// 打开面板。焦点在空白窗口时填入该窗口，否则自动选位，当前标签页放不下时新建标签页。`inNewTab` 时直接放进新标签页，当前标签页为空则就地使用。
    @discardableResult
    public func open(_ kind: PanelDescriptor.Kind, inNewTab: Bool = false) -> UUID {
        if !inNewTab, let blank = focusedBlank {
            fill(blank, with: kind)
            return blank
        }
        let panel = PanelDescriptor(kind: kind)
        if let current = currentWindow, let size = windows[current.id]?.tiles.areaSize {
            if inNewTab, current.active.root != nil {
                layout.addTab(panel, in: current.id)
            } else {
                layout.place(panel, in: current.id, size: size)
            }
        } else {
            activeWindow = layout.openWindow(panel)
        }
        apply()
        return panel.id
    }

    /// 在当前标签页新增一个空白窗口，由用户在其中选择内容。实在放不下时放进新标签页。
    public func addPanel() {
        guard let current = currentWindow else { openWindow(.blank); return }
        // 空标签页本身就是选择列表。
        guard current.active.root != nil, let size = windows[current.id]?.tiles.areaSize else { return }
        layout.place(PanelDescriptor(kind: .blank), in: current.id, size: size, isCompact: true)
        apply()
    }

    private var focusedBlank: UUID? { focusedPanel.flatMap { layout.panel($0) }.flatMap { $0.kind == .blank ? $0.id : nil } }

    private func fill(_ id: UUID, with kind: PanelDescriptor.Kind) {
        let old = content(id)
        replaceContent(id, with: makeContent(PanelDescriptor(id: id, kind: kind)))
        // 选择操作来自旧内容自身的事件处理，延后释放。
        Task { await old?.close() }
    }

    /// 切换到已打开的面板。从空白窗口切换过去时，该空白窗口不再需要，随之关闭。
    public func reveal(_ id: UUID) {
        guard let window = layout.window(containing: id) else { return }
        let blank = focusedBlank
        layout.focus(id)
        activeWindow = window.id
        if let blank, blank != id { close(blank) } else { apply() }
        if showsWindows { windows[window.id]?.window?.makeKeyAndOrderFront(nil) }
    }

    @discardableResult
    public func openWindow(_ kind: PanelDescriptor.Kind) -> UUID {
        let panel = PanelDescriptor(kind: kind)
        activeWindow = layout.openWindow(panel)
        apply()
        return panel.id
    }

    /// 沿用当前对象：服务器再连接一次，其余在相同目录打开终端。
    public func split(_ edge: Edge) {
        guard let target = focusedPanel, canSplit(target, edge), let source = content(target) else { NSSound.beep(); return }
        let panel = PanelDescriptor(kind: source.splitKind)
        layout.insert(panel, at: edge, of: target)
        apply()
        (content(panel.id) as? SSHPanel)?.connect()
    }

    private func canSplit(_ panel: UUID, _ edge: Edge) -> Bool {
        guard let size = panels[panel]?.frame.size else { return false }
        let minimum = TileMetrics.manualMinimum
        return edge.axis == .horizontal ? size.width >= minimum.width * 2 + TileMetrics.gap : size.height >= minimum.height * 2 + TileMetrics.gap
    }

    /// 就地换成另一种内容，位置和标识不变。
    public func replaceContent(_ id: UUID, with content: any PanelContent) {
        guard let view = panels[id] else { return }
        view.content.onChange = nil
        view.replaceContent(content)
        content.onChange = { [weak self] in self?.contentChanged(id) }
        content.activate()
        contentChanged(id)
        layout.updatePanel(id, kind: content.restorableKind)
        apply()
    }

    // MARK: 移动与焦点

    @discardableResult
    public func move(_ panel: UUID, to drop: DropTarget) -> Bool {
        guard layout.move(panel, to: drop) else { return false }
        let window = layout.window(containing: panel)?.id
        if let window, window != activeWindow, showsWindows { windows[window]?.window?.makeKeyAndOrderFront(nil) }
        activeWindow = window
        apply()
        return true
    }

    public func moveToNewWindow(_ panel: UUID) {
        guard let window = layout.moveToNewWindow(panel) else { return }
        activeWindow = window
        apply()
    }

    func dragChanged(isActive: Bool, succeeded: Bool) {
        if isActive {
            tabsBeforeDrag = Dictionary(uniqueKeysWithValues: layout.windows.map { ($0.id, $0.activeTab) })
        } else if let before = tabsBeforeDrag {
            tabsBeforeDrag = nil
            guard !succeeded else { return }
            for tab in before.values { layout.activateTab(tab) }
            apply()
        }
    }

    // MARK: 标签页

    func newPanel(in window: UUID) {
        activeWindow = window
        addPanel()
    }

    func newTab(in window: UUID) {
        guard layout.addTab(in: window) != nil else { return }
        activeWindow = window
        apply()
    }

    public func activateTab(_ id: UUID) {
        guard let window = layout.window(ofTab: id), window.activeTab != id else { return }
        layout.activateTab(id)
        apply()
    }

    /// `name` 为 nil 时保持不变，为空时恢复默认名称。
    func renameTab(_ id: UUID, to name: String?) {
        if let name { layout.renameTab(id, to: name) }
        apply()
    }

    func moveTab(_ id: UUID, to position: Int) {
        layout.moveTab(id, to: position)
        apply()
    }

    func requestCloseTab(_ id: UUID) {
        guard let window = layout.window(ofTab: id), let tab = layout.tab(id) else { return }
        confirm(tab.panels.map(\.id), in: window.id, title: "关闭此标签页？") { [weak self] in self?.closeTab(id) }
    }

    public func focus(toward edge: Edge) {
        guard let current = focusedPanel, let next = layout.neighbor(of: current, toward: edge) else { return }
        layout.focus(next)
        apply()
    }

    public func focusChanged(_ panel: UUID) {
        guard !isApplying, layout.tab(containing: panel)?.focused != panel else { return }
        layout.focus(panel)
        apply()
    }

    func resize(_ gutter: Gutter, from start: [Double], by delta: CGFloat) {
        layout.resize(gutter, from: start, by: delta)
        apply()
    }

    func equalize(split: UUID) {
        layout.equalize(split: split)
        apply()
    }

    func windowBecameKey(_ id: UUID) { activeWindow = id }
    func frameChanged(_ frame: CGRect, window: UUID) { layout.setFrame(frame, window: window); scheduleSave() }

    // MARK: 关闭

    public func requestClose(_ panel: UUID) {
        guard let window = layout.window(containing: panel) else { return }
        confirm([panel], in: window.id, title: "关闭此窗口？") { [weak self] in self?.close(panel) }
    }

    func requestCloseWindow(_ id: UUID) {
        guard let window = layout.window(id) else { return }
        confirm(window.panels.map(\.id), in: id, title: "关闭此 macOS 窗口？") { [weak self] in
            guard let self, let window = layout.window(id) else { return }
            window.tabs.forEach { self.closeTab($0.id) }
        }
    }

    public func close(_ panel: UUID) {
        guard layout.panel(panel) != nil else { return }
        layout.remove(panel)
        discard([panel])
    }

    public func closeTab(_ id: UUID) {
        guard let tab = layout.tab(id) else { return }
        layout.closeTab(id)
        discard(tab.panels.map(\.id))
    }

    private func discard(_ ids: [UUID]) {
        let closing = ids.compactMap { panels.removeValue(forKey: $0) }
        ended.subtract(ids)
        closing.forEach { $0.content.onChange = nil }
        apply()
        for view in closing {
            view.removeFromSuperview()
            Task { await view.content.close() }
        }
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

    public var closeWarnings: [String] { contents.compactMap(\.closeWarning) }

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
        // 后台标签页的面板等到首次显示时才创建。
        for panel in layout.windows.flatMap(\.active.panels) where panels[panel.id] == nil { create(panel) }
        marks.subtract(layout.windows.map(\.activeTab))
        let ids = Set(layout.windows.map(\.id))
        for window in layout.windows {
            let controller = windows[window.id] ?? WorkbenchWindow(layout: window, workbench: self, empty: makeEmptyTab?())
            let isNew = windows.updateValue(controller, forKey: window.id) == nil
            controller.render(window) { panels[$0] }
            if isNew, showsWindows { controller.showWindow(nil) }
        }
        for (id, controller) in windows where !ids.contains(id) {
            windows[id] = nil
            controller.window?.delegate = nil
            controller.close()
        }
        if let activeWindow, !ids.contains(activeWindow) { self.activeWindow = layout.windows.last?.id }
        onLayoutChange?()
    }

    private func create(_ panel: PanelDescriptor) {
        let id = panel.id, content = makeContent(panel), view = PanelView(panelID: id, content: content)
        view.onClose = { [weak self] in self?.requestClose(id) }
        view.header.onZoom = { [weak self] in self?.toggleZoom(panel: id) }
        view.header.onDrag = { [weak self] in self?.dragChanged(isActive: $0, succeeded: $1) }
        view.header.makeMenu = { [weak self] in self?.menu(for: id) ?? NSMenu() }
        content.onChange = { [weak self] in self?.contentChanged(id) }
        panels[id] = view
        // 先登记再启动，启动过程中的状态变化才能找到面板。
        content.activate()
    }

    private func contentChanged(_ id: UUID) {
        guard let view = panels[id] else { return }
        view.refresh()
        guard let tab = layout.tab(containing: id), let window = layout.window(ofTab: tab.id) else { return }
        if view.content.hasEnded {
            if ended.insert(id).inserted, window.activeTab != tab.id { marks.insert(tab.id) }
        } else { ended.remove(id) }
        windows[window.id]?.renderTitles(window)
    }

    /// macOS 窗口的标题，取当前焦点面板的名称。
    func title(ofWindow window: WindowLayout) -> String {
        window.active.focused.flatMap { layout.panel($0) }.map(title(of:)) ?? tabItem(window.active, isActive: true).title
    }

    func tabItem(_ tab: TabLayout, isActive: Bool) -> TabBar.Item {
        TabBar.Item(id: tab.id, title: tab.name ?? tab.panels.first.map(title(of:)) ?? "新标签页", symbol: tab.panels.first.map(symbol(of:)) ?? "square.grid.2x2",
                    isActive: isActive, isMarked: marks.contains(tab.id))
    }

    private func symbol(of panel: PanelDescriptor) -> String {
        if let content = content(panel.id) { return content.symbol }
        return switch panel.kind {
        case .terminal: "terminal"
        case .ssh: "server.rack"
        case .accounts: "person.crop.circle"
        case .project: "folder"
        case .blank: "macwindow"
        }
    }

    private func title(of panel: PanelDescriptor) -> String { content(panel.id)?.title ?? describe?(panel.kind) ?? "窗口" }

    @objc private func systemDidWake() { panels.values.forEach { $0.content.systemDidWake() } }

    /// 稍后保存，合并短时间内的多次变化。
    public func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        for (id, view) in panels { layout.updatePanel(id, kind: view.content.restorableKind) }
        try? store.save(layout)
    }

    // MARK: 菜单

    /// 面板标题栏的“⋯”菜单。
    func menu(for id: UUID) -> NSMenu {
        let menu = NSMenu()
        guard let content = content(id) else { return menu }
        if let views = content.views, views.available.count > 1 {
            menu.addItem(ActionItem(views.isPinned ? "取消固定" : "固定为\(views.current.title)", perform: views.togglePin))
        }
        for command in panelCommands?(id) ?? [] { menu.addItem(ActionItem(command.title, perform: command.perform)) }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        func item(_ title: String, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, _ perform: @escaping (WorkbenchController) -> Void) {
            menu.addItem(ActionItem(title, key: key, modifiers: modifiers) { [weak self] in
                guard let self else { return }
                focusChanged(id)
                perform(self)
            })
        }
        item("向右分屏", "d") { $0.split(.right) }
        item("向下分屏", "d", [.command, .shift]) { $0.split(.bottom) }
        item("放大或还原", "\r", [.command, .shift]) { $0.toggleZoom(panel: id) }
        item("移到新 macOS 窗口") { $0.moveToNewWindow(id) }
        menu.addItem(.separator())
        item("关闭窗口", "w") { $0.requestClose(id) }
        return menu
    }

    private func toggleZoom(panel id: UUID) {
        layout.toggleZoom(id)
        apply()
    }

    @objc public func newTerminal(_ sender: Any?) {
        // 服务器窗口中新建的是本地终端。
        let kind = focusedPanel.flatMap(content)?.splitKind
        if case .terminal? = kind { open(kind!) } else { open(.terminal(directory: nil)) }
    }
    @objc public func newPanel(_ sender: Any?) { addPanel() }
    @objc public func newWindow(_ sender: Any?) { openWindow(.terminal(directory: nil)) }
    @objc public func newTab(_ sender: Any?) {
        if let window = currentWindow { newTab(in: window.id) } else { newWindow(sender) }
    }
    @objc public func closeCurrentTab(_ sender: Any?) { if let window = currentWindow { requestCloseTab(window.activeTab) } }
    @objc public func splitRight(_ sender: Any?) { split(.right) }
    @objc public func splitDown(_ sender: Any?) { split(.bottom) }
    @objc public func splitLeft(_ sender: Any?) { split(.left) }
    @objc public func splitUp(_ sender: Any?) { split(.top) }
    @objc public func focusLeft(_ sender: Any?) { focus(toward: .left) }
    @objc public func focusRight(_ sender: Any?) { focus(toward: .right) }
    @objc public func focusUp(_ sender: Any?) { focus(toward: .top) }
    @objc public func focusDown(_ sender: Any?) { focus(toward: .bottom) }
    /// 空标签页中没有面板，改为关闭标签页。
    @objc public func closePanel(_ sender: Any?) { if let id = focusedPanel { requestClose(id) } else { closeCurrentTab(sender) } }
    @objc public func detachPanel(_ sender: Any?) { if let id = focusedPanel { moveToNewWindow(id) } }
    @objc public func toggleZoom(_ sender: Any?) { if let id = focusedPanel { toggleZoom(panel: id) } }
    @objc public func equalizePanels(_ sender: Any?) {
        guard let window = currentWindow else { return }
        layout.equalize(tab: window.activeTab)
        apply()
    }
    /// 菜单项的 `tag` 为 1 到 9，9 固定指最后一个标签页。
    @objc public func selectTab(_ sender: NSMenuItem) { if let tab = tab(numbered: sender.tag) { activateTab(tab) } }
    @objc public func search(_ sender: Any?) { showSearch?(focusedWindow.flatMap(window)) }

    private func tab(numbered number: Int) -> UUID? {
        guard let tabs = currentWindow?.tabs else { return nil }
        return number == 9 ? tabs.last?.id : tabs.indices.contains(number - 1) ? tabs[number - 1].id : nil
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(selectTab) { return tab(numbered: item.tag) != nil }
        return item.action.map(isEnabled) ?? true
    }

    private func isEnabled(_ action: Selector) -> Bool {
        let tabCount = currentWindow?.active.panels.count ?? 0
        func canSplitFocused(_ edge: Edge) -> Bool { focusedPanel.map { canSplit($0, edge) } ?? false }
        switch action {
        case #selector(newTerminal), #selector(newWindow), #selector(newTab(_:)): return true
        case #selector(newPanel(_:)): return currentWindow?.active.root != nil || currentWindow == nil
        // 对话框打开时先处理对话框。
        case #selector(search): return focusedWindow.flatMap(window)?.attachedSheet == nil
        case #selector(closePanel), #selector(closeCurrentTab): return currentWindow != nil
        case #selector(splitRight), #selector(splitLeft): return canSplitFocused(.right)
        case #selector(splitDown), #selector(splitUp): return canSplitFocused(.bottom)
        case #selector(toggleZoom(_:)), #selector(equalizePanels): return tabCount > 1
        case #selector(detachPanel): return focusedPanel != nil && (currentWindow?.panels.count ?? 0) > 1
        default: return tabCount > 0
        }
    }
}
