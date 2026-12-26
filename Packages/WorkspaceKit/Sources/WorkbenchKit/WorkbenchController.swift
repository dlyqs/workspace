import AppKit
import WorkspaceCore

extension NSAlert {
    /// 破坏性操作必须明确选择，回车和 Esc 均可安全取消。
    @MainActor public static func confirming(_ title: String, detail: String, action: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        // 多面板退出或超长名称时，滚动完整清单，保留默认取消和明确的操作按钮。
        let longTitle = title.count > 60 || title.contains(where: \.isNewline)
        alert.messageText = longTitle ? "确认要" + action + "？" : title
        if longTitle || detail.count > 240 || detail.filter(\.isNewline).count > 5 {
            alert.informativeText = "请核对以下对象和操作影响。"
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(x: 0, y: 0, width: 320, height: 140)
            scroll.hasHorizontalScroller = false
            scroll.hasVerticalScroller = true
            if let text = scroll.documentView as? NSTextView {
                text.isEditable = false
                text.isRichText = false
                text.isHorizontallyResizable = false
                text.textContainer?.widthTracksTextView = true
                text.font = .systemFont(ofSize: NSFont.systemFontSize)
                text.textContainerInset = NSSize(width: 6, height: 6)
                text.string = longTitle ? title + "\n" + detail : detail
                text.setAccessibilityLabel("操作对象和影响")
            }
            alert.accessoryView = scroll
        } else {
            alert.informativeText = detail
        }
        alert.addButton(withTitle: "取消")
        let button = alert.addButton(withTitle: action)
        button.hasDestructiveAction = true
        button.keyEquivalent = ""
        return alert
    }
}

/// 工作台的唯一协调者：修改布局、维护面板内容，并让窗口与布局保持一致。
@MainActor
public final class WorkbenchController: NSObject, NSMenuItemValidation {
    public private(set) var layout = WorkspaceLayout()
    private let store: LayoutStore
    let showsWindows: Bool
    private let makeContent: (PanelDescriptor) -> any PanelContent
    let preferences: UserDefaults
    var startPanel: UUID?
    public var makeStart: (() -> NSView)?
    public var projectBadge: ((UUID) -> ProjectBadge?)?
    public var openChanges: ((UUID) -> Void)?
    public var openFolder: (() -> Void)?
    func surface(_ id: UUID) -> WorkbenchSurface? { windows[id]?.surface }
    func updateNavigation() {
        for window in layout.windows { windows[window.id]?.render(window) { panels[$0] } }
    }

    /// 空标签页中显示的打开入口。
    public var makeEmptyTab: (() -> NSView)?
    /// 尚未创建内容的面板名称，例如后台标签页中的服务器。
    public var describe: ((PanelDescriptor.Kind) -> String)?
    /// 标题栏菜单中的附加命令。
    public var panelCommands: ((UUID) -> [(title: String, perform: @MainActor () -> Void)])?
    /// “搜索并打开”，参数为当前 macOS 窗口。
    public var showSearch: ((NSWindow?) -> Void)?
    public var showTabs: ((NSWindow) -> Void)?
    public var showFileSearch: ((UUID) -> Void)?
    public var showTextSearch: ((UUID) -> Void)?
    public var doubleShiftEnabled: Bool {
        get { !preferences.bool(forKey: "disableDoubleShift") }
        set { preferences.set(!newValue, forKey: "disableDoubleShift") }
    }
    public var canFindFile: Bool {
        guard let id = focusedPanel, let source = content(id), let window = focusedWindow.flatMap(window),
              window.attachedSheet == nil, showFileSearch != nil else { return false }
        return source.views != nil || source is TerminalPanel
    }

    /// 与 open 共用 TabLayout 的选位算法。nil 表示需要新标签。
    public var nextPanelEdge: Edge? {
        guard let current = currentWindow, let size = windows[current.id]?.tiles.areaSize else { return nil }
        return current.active.automaticPlacement(in: size, isCompact: false)?.edge
    }

    public func destination(compact: Bool = false) -> String {
        guard let current = currentWindow, let size = windows[current.id]?.tiles.areaSize else { return "新 macOS 窗口" }
        if current.active.root == nil { return "当前空标签页" }
        if !compact, focusedBlank != nil { return "当前空白面板" }
        return Self.destination(for: current.active, size: size, compact: compact)
    }

    static func destination(for tab: TabLayout, size: CGSize, compact: Bool) -> String {
        guard let place = tab.automaticPlacement(in: size, isCompact: compact) else { return "新标签页" }
        let edge = place.edge == .right ? "右侧" : "下方"
        guard place.target != tab.focused, let offset = tab.panels.firstIndex(where: { $0.id == place.target }) else { return edge }
        return "面板 \(offset + 1) 的" + edge
    }

    public private(set) var recentPanels: [UUID] = []
    private func rememberFocus() {
        guard tabsBeforeDrag == nil, let id = focusedPanel, recentPanels.first != id else { return }
        recentPanels.removeAll { $0 == id }
        recentPanels.insert(id, at: 0)
    }
    public var previousPanelID: UUID? {
        guard let current = currentWindow else { return nil }
        let ids = Set(current.panels.map(\.id))
        return recentPanels.first { $0 != current.active.focused && ids.contains($0) }
    }

    @objc public func previousPanel(_ sender: Any?) {
        guard let id = previousPanelID else { return }
        focusedWindow.flatMap(surface)?.showOverlay(false)
        layout.focus(id)
        apply()
    }

    /// 布局每次变化后调用。
    public var onLayoutChange: (() -> Void)?
    private var panels: [UUID: PanelView] = [:]
    private var windows: [UUID: WorkbenchWindow] = [:]
    private var activeWindow: UUID?
    private var saveTask: Task<Void, Never>?
    private var isApplying = false
    /// 按面板记录程序结束与未读提醒，避免移动或关闭后原标签仍有标记。
    private var ended: Set<UUID> = []
    private var marks: Set<UUID> = []
    private var projectNames: [String: String] = [:]
    /// 拖动面板开始时各 macOS 窗口的当前标签页，取消时还原。
    private var tabsBeforeDrag: [UUID: UUID]?
    private var windowBeforeDrag: UUID?

    /// `showsWindows` 为 false 时窗口只存在于内存中，供无界面测试使用。
    public init(store: LayoutStore, showsWindows: Bool = true, preferences: UserDefaults = .standard,
                makeContent: @escaping (PanelDescriptor) -> any PanelContent) {
        self.preferences = preferences
        self.store = store
        self.showsWindows = showsWindows
        self.makeContent = makeContent
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    // MARK: 打开与恢复

    /// 恢复上次布局。只重建本地 shell，SSH 等待用户点击。
    public func restore(allowStart: Bool = true) {
        if let saved = store.load() { layout = saved }
        if layout.windows.isEmpty {
            let panel = PanelDescriptor(kind: .terminal(directory: nil))
            layout.openWindow(panel)
            if allowStart && startEnabled && makeStart != nil { startPanel = panel.id }
        }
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
            windowBeforeDrag = activeWindow
            tabsBeforeDrag = Dictionary(uniqueKeysWithValues: layout.windows.map { ($0.id, $0.activeTab) })
        } else if let before = tabsBeforeDrag {
            tabsBeforeDrag = nil
            for controller in windows.values {
                controller.tiles.clearDrop()
                controller.surface.showOverlay(false)
            }
            if !succeeded { activeWindow = windowBeforeDrag }
            windowBeforeDrag = nil
            // 路过的其他窗口同样恢复，只有成功的目标窗口保留落点。
            for (id, tab) in before where !succeeded || id != activeWindow { layout.activateTab(tab) }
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
        confirm(tab.panels.map(\.id), in: window.id, title: "关闭标签页“\(tabItem(tab, isActive: true).title)”中的 \(tab.panels.count) 个面板？") { [weak self] in self?.closeTab(id) }
    }

    public func focus(toward edge: Edge) {
        guard let current = focusedPanel, let next = layout.neighbor(of: current, toward: edge) else { return }
        layout.focus(next)
        apply()
    }

    public func focusChanged(_ panel: UUID) {
        // 旧窗口失焦或面板移出时，迟到的响应者通知不能重新选中后台标签。
        guard !isApplying, let window = layout.window(containing: panel),
              window.active.visible?.contains(panel) == true, window.active.focused != panel else { return }
        layout.focus(panel)
        apply()
    }

    /// 点到另一窗口时，AppKit 的 keyWindow 通知可能晚于内容的鼠标处理。
    func mouseDown(in window: UUID, panel: UUID?) {
        guard !isApplying, let layoutWindow = layout.window(window) else { return }
        if let panel, layoutWindow.active.visible?.contains(panel) == true, layoutWindow.active.focused != panel {
            activeWindow = window
            layout.focus(panel)
            apply()
        } else if activeWindow != window {
            windowBecameKey(window)
        }
    }

    func resize(_ gutter: Gutter, from start: [Double], by delta: CGFloat) {
        layout.resize(gutter, from: start, by: delta)
        apply()
    }

    func equalize(split: UUID) {
        layout.equalize(split: split)
        apply()
    }

    func windowBecameKey(_ id: UUID) {
        let changed = activeWindow != id
        activeWindow = id
        rememberFocus()
        if changed { onLayoutChange?() }
    }
    func frameChanged(_ frame: CGRect, window: UUID) { layout.setFrame(frame, window: window); scheduleSave() }

    // MARK: 关闭

    public func requestClose(_ panel: UUID) {
        guard let window = layout.window(containing: panel) else { return }
        confirm([panel], in: window.id, title: "关闭面板“\(panels[panel]?.content.title ?? "当前面板")”？") { [weak self] in self?.close(panel) }
    }

    func requestCloseWindow(_ id: UUID) {
        guard let window = layout.window(id) else { return }
        confirm(window.panels.map(\.id), in: id, title: "关闭此 macOS 窗口中的 \(window.tabs.count) 个标签页？") { [weak self] in
            guard let self, let window = layout.window(id) else { return }
            // 整窗关闭只呈现一次，避免逐页切换唤醒从未显示过的会话。
            for tab in window.tabs { layout.closeTab(tab.id) }
            discard(window.panels.map(\.id), returningIn: window.id)
        }
    }

    public func close(_ panel: UUID) {
        guard let window = layout.window(containing: panel) else { return }
        layout.remove(panel)
        discard([panel], returningIn: window.active.focused == panel ? window.id : nil)
    }

    public func closeTab(_ id: UUID) {
        guard let tab = layout.tab(id), let window = layout.window(ofTab: id) else { return }
        layout.closeTab(id)
        discard(tab.panels.map(\.id), returningIn: window.activeTab == id ? window.id : nil)
    }

    private func discard(_ ids: [UUID], returningIn windowID: UUID?) {
        let closing = ids.compactMap { panels.removeValue(forKey: $0) }
        ended.subtract(ids)
        marks.subtract(ids)
        recentPanels.removeAll { ids.contains($0) }
        if let windowID {
            if let window = layout.window(windowID) {
                let available = Set(window.panels.map(\.id))
                if let next = recentPanels.first(where: available.contains) { layout.focus(next) }
            } else if windowID == activeWindow {
                activeWindow = recentPanels.first.flatMap { layout.window(containing: $0)?.id } ?? layout.windows.last?.id
            }
        }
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
        let alert = NSAlert.confirming(title, detail: warnings.joined(separator: "\n") + "\n关闭会结束这些程序或连接。", action: "关闭")
        alert.beginSheetModal(for: window) { if $0 == .alertSecondButtonReturn { action() } }
    }

    public var closeWarnings: [String] { contents.compactMap(\.closeWarning) }

    /// 退出前保存布局并回收全部子进程。
    public func shutdown() async {
        saveNow()
        for view in panels.values { view.content.onChange = nil }
        let closing = panels.values.map { view in Task { await view.content.close() } }
        for task in closing { await task.value }
    }

    // MARK: 呈现

    private func apply() {
        isApplying = true
        defer { isApplying = false; scheduleSave() }
        if let startPanel, layout.windows.count != 1 || layout.windows[0].tabs.count != 1 ||
            layout.panels.count != 1 || layout.panels.first?.id != startPanel || (content(startPanel) != nil && !(content(startPanel) is TerminalPanel)) {
            self.startPanel = nil
        }
        // 拖动时只预览布局。经过一个未打开的标签不能启动其中的 shell。
        if tabsBeforeDrag == nil {
            for panel in layout.windows.flatMap(\.active.panels) where panels[panel.id] == nil { create(panel) }
        }
        projectNames = Self.projectNames(for: layout.panels)
        if !marks.isEmpty, tabsBeforeDrag == nil {
            for window in layout.windows { marks.subtract(window.active.panels.map(\.id)) }
        }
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
        rememberFocus()
        if tabsBeforeDrag == nil { onLayoutChange?() }
    }

    private func create(_ panel: PanelDescriptor) {
        let id = panel.id, content = makeContent(panel), view = PanelView(panelID: id, content: content)
        view.onClose = { [weak self] in self?.requestClose(id) }
        view.configureHeader = { [weak self] header in
            header.onFindFile = { [weak self] in
                self?.focusChanged(id)
                self?.findFile(nil)
            }
            header.onZoom = { [weak self] in self?.toggleZoom(panel: id) }
            header.onDrag = { [weak self] in self?.dragChanged(isActive: $0, succeeded: $1) }
            header.makeMenu = { [weak self] in self?.menu(for: id) ?? NSMenu() }
        }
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
            if ended.insert(id).inserted, window.activeTab != tab.id { marks.insert(id) }
        } else {
            ended.remove(id)
            marks.remove(id)
        }
        windows[window.id]?.renderTitles(window)
    }

    /// macOS 窗口的标题，取当前焦点面板的名称。
    func title(ofWindow window: WindowLayout) -> String {
        window.active.focused.flatMap { layout.panel($0) }.map(title(of:)) ?? tabItem(window.active, isActive: true).title
    }

    /// 只比较布局中的路径，不访问磁盘。取足以区别同名项目的最短后缀。
    private static func projectNames(for panels: [PanelDescriptor]) -> [String: String] {
        var groups: [String: Set<String>] = [:]
        for panel in panels {
            if case let .project(pane) = panel.kind { groups[(pane.path as NSString).lastPathComponent, default: []].insert(pane.path) }
        }
        var names: [String: String] = [:]
        for (name, paths) in groups {
            for path in paths {
                var suffix = name
                if paths.count > 1 {
                    for part in path.split(separator: "/").dropLast().reversed() {
                        suffix = part + "/" + suffix
                        if !paths.contains(where: { $0 != path && $0.hasSuffix("/" + suffix) }) { break }
                    }
                    if paths.contains(where: { $0 != path && $0.hasSuffix("/" + suffix) }) { suffix = path }
                }
                names[path] = suffix
            }
        }
        return names
    }

    public func panelTitle(_ panel: PanelDescriptor) -> String {
        if case let .project(pane) = panel.kind { return projectNames[pane.path] ?? (pane.path as NSString).lastPathComponent }
        return title(of: panel)
    }

    private func representative(_ tab: TabLayout) -> PanelDescriptor? {
        if horizontalTabs { return tab.panels.first }
        return tab.panels.first { $0.id == tab.focused } ?? tab.panels.first
    }

    public func tabTitle(_ tab: TabLayout) -> String {
        if let name = tab.name { return name }
        guard let first = representative(tab) else { return "新标签页" }
        // 手动名称优先，终端使用稳定目录名。
        if let terminal = content(first.id) as? TerminalPanel { return terminal.tabTitle }
        return panelTitle(first)
    }

    public func issues(in tab: TabLayout) -> [String] {
        tab.panels.enumerated().compactMap { index, panel in
            guard let source = content(panel.id) else { return nil }
            let status = source.status
            guard source.hasEnded || (status != nil && status?.level != .normal) else { return nil }
            let issue = status?.text ?? "终端已结束"
            return "\(index + 1) · \(panelTitle(panel)) \(issue)"
        }
    }

    func tabItem(_ tab: TabLayout, isActive: Bool) -> TabBar.Item {
        TabBar.Item(id: tab.id, title: tabTitle(tab), symbol: representative(tab).map(symbol(of:)) ?? "square.grid.2x2",
                    isActive: isActive, isMarked: !marks.isEmpty && tab.panels.contains { marks.contains($0.id) }, isNamed: tab.name != nil)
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

    private func title(of panel: PanelDescriptor) -> String { content(panel.id)?.title ?? describe?(panel.kind) ?? "面板" }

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
        guard tabsBeforeDrag == nil else { return }
        for (id, view) in panels { layout.updatePanel(id, kind: view.content.restorableKind) }
        try? store.save(layout)
    }

    // MARK: 菜单

    /// 面板标题栏的“⋯”菜单。
    func menu(for id: UUID) -> NSMenu {
        let menu = NSMenu()
        guard let content = content(id) else { return menu }
        // 侧栏也提供非当前面板的菜单。只在执行时切换，失效或被替换的对象不再接收命令。
        let activate: @MainActor () -> WorkbenchController? = { [weak self, weak content] in
            guard let self, let content, self.content(id) === content,
                  let window = layout.window(containing: id) else { return nil }
            surface(window.id)?.showOverlay(false)
            if focusedPanel != id {
                activeWindow = window.id
                layout.focus(id)
                apply()
            }
            return self
        }
        if let status = content.status {
            menu.addItem(NSMenuItem(title: status.text, action: nil, keyEquivalent: ""))
            if let action = status.action {
                menu.addItem(ActionItem(action.title) { [weak self] in
                    // 打开菜单期间进程可能已经恢复，不能重放过期操作。
                    guard let self, let current = self.content(id)?.status,
                          current.text == status.text, current.action?.title == action.title else { return }
                    if activate() != nil { current.action?.perform() }
                })
            }
            menu.addItem(.separator())
        }
        if let views = content.views, views.available.count > 1 {
            if !views.isPinned {
                let region = NSMenuItem(title: "切换区域", action: nil, keyEquivalent: "")
                let choices = NSMenu()
                for view in views.available {
                    choices.addItem(ActionItem(view.title, isOn: view == views.current) {
                        activate()?.content(id)?.views?.select(view)
                    })
                }
                region.submenu = choices
                menu.addItem(region)
            }
            if !views.isPinned, !views.layouts.isEmpty {
                let layout = NSMenuItem(title: "布局", action: nil, keyEquivalent: "")
                var options = views
                options.arrange = { mode in activate()?.content(id)?.views?.arrange(mode) }
                layout.submenu = PanelHeader.layoutMenu(options)
                menu.addItem(layout)
            }
            menu.addItem(ActionItem(views.isPinned ? "取消固定" : "固定为\(views.current.title)") {
                guard let current = activate()?.content(id)?.views, current.isPinned == views.isPinned, current.current == views.current else { return }
                current.togglePin()
            })
        }
        for command in panelCommands?(id) ?? [] {
            menu.addItem(ActionItem(command.title) { if activate() != nil { command.perform() } })
        }
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        func item(_ title: String, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, _ perform: @escaping @MainActor (WorkbenchController) -> Void) {
            menu.addItem(ActionItem(title, key: key, modifiers: modifiers) { if let desk = activate() { perform(desk) } })
        }
        item(content.views == nil ? "向右分屏" : "向右分屏（新终端）", "d") { $0.split(.right) }
        item(content.views == nil ? "向下分屏" : "向下分屏（新终端）", "d", [.command, .shift]) { $0.split(.bottom) }
        if let zoom = layout.tab(containing: id)?.zoomed, zoom != id {
            menu.addItem(ActionItem("切换放大到此面板") { _ = activate() })
        } else {
            item(zoomTitle(for: id), "\r", [.command, .shift]) { $0.toggleZoom(panel: id) }
        }
        item("移到新 macOS 窗口") { $0.moveToNewWindow(id) }
        menu.addItem(.separator())
        menu.addItem(ActionItem("关闭面板", key: "w") { [weak self] in self?.requestClose(id) })
        return menu
    }

    private func zoomTitle(for id: UUID) -> String {
        guard let tab = layout.tab(containing: id), tab.zoomed == id else { return "放大面板" }
        return "还原（已隐藏 \(tab.panels.count - 1) 个面板）"
    }

    @objc public func panelMenu(_ sender: Any?) {
        guard let id = focusedPanel, let panel = panels[id] else { return }
        let anchor = panel.integratedHeader ? windows[focusedWindow ?? id]?.bar.header ?? panel.header : panel.header
        menu(for: id).popUp(positioning: nil, at: NSPoint(x: 8, y: anchor.bounds.height), in: anchor)
    }

    @objc public func allTabs(_ sender: Any?) {
        if let id = focusedWindow { showAllTabs(in: id) }
    }

    func showAllTabs(in id: UUID) {
        guard let window = window(id), window.attachedSheet == nil else { return }
        activeWindow = id
        showTabs?(window)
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
    @objc public func findText(_ sender: Any?) {
        if canFindFile, let id = focusedPanel { showTextSearch?(id) }
    }

    @objc public func findFile(_ sender: Any?) {
        if canFindFile, let id = focusedPanel { showFileSearch?(id) }
    }
    @objc public func toggleDoubleShift(_ sender: Any?) { doubleShiftEnabled.toggle() }
    @objc public func search(_ sender: Any?) {
        focusedWindow.flatMap(surface)?.showOverlay(false)
        showSearch?(focusedWindow.flatMap(window))
    }

    private func tab(numbered number: Int) -> UUID? {
        guard let tabs = currentWindow?.tabs else { return nil }
        return number == 9 ? tabs.last?.id : tabs.indices.contains(number - 1) ? tabs[number - 1].id : nil
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleHorizontalTabs) {
            item.state = horizontalTabs ? .on : .off
            return true
        }
        if item.action == #selector(toggleStart) {
            item.state = startEnabled ? .on : .off
            return true
        }
        if item.action == #selector(toggleSidebar) {
            item.title = focusedWindow.flatMap(surface)?.sidebarAction ?? "显示窗口侧栏"
            return currentWindow != nil
        }
        if item.action == #selector(toggleDoubleShift) {
            item.state = doubleShiftEnabled ? .on : .off
            return true
        }
        if item.action == #selector(previousPanel) { return previousPanelID != nil }
        if item.action == #selector(allTabs) { return showTabs != nil && currentWindow != nil && focusedWindow.flatMap(window)?.attachedSheet == nil }
        if item.action == #selector(newPanel(_:)) { item.title = "新建面板（\(destination(compact: true))）" }
        if item.action == #selector(newTerminal) { item.title = "新建终端（\(destination())）" }
        if item.action == #selector(toggleZoom(_:)) { item.title = focusedPanel.map(zoomTitle) ?? "放大面板" }
        if item.action == #selector(findFile) { return canFindFile }
        if item.action == #selector(findText) { return canFindFile && showTextSearch != nil }
        if item.action == #selector(selectTab) { return tab(numbered: item.tag) != nil }
        if let action = item.action,
           let split = [#selector(splitRight): "向右分屏", #selector(splitLeft): "向左分屏",
                        #selector(splitDown): "向下分屏", #selector(splitUp): "向上分屏"][action] {
            item.title = split + (focusedPanel.flatMap(content)?.views == nil ? "" : "（新终端）")
        }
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
        case #selector(focusLeft): return focusedPanel.flatMap { layout.neighbor(of: $0, toward: .left) } != nil
        case #selector(focusRight): return focusedPanel.flatMap { layout.neighbor(of: $0, toward: .right) } != nil
        case #selector(focusUp): return focusedPanel.flatMap { layout.neighbor(of: $0, toward: .top) } != nil
        case #selector(focusDown): return focusedPanel.flatMap { layout.neighbor(of: $0, toward: .bottom) } != nil
        case #selector(detachPanel): return focusedPanel != nil && (currentWindow?.panels.count ?? 0) > 1
        default: return tabCount > 0
        }
    }
}
