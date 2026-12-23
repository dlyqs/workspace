import AppKit
import WorkspaceCore

/// 在事件分发前得知鼠标按在哪个面板上。内容中的按钮和勾选框不会成为第一响应者，仅靠焦点变化无法判断。
private final class ClickTrackingWindow: NSWindow {
    var onMouseDown: ((NSView) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if [.leftMouseDown, .rightMouseDown].contains(event.type), let frame = contentView?.superview,
           let view = frame.hitTest(frame.convert(event.locationInWindow, from: nil)) { onMouseDown?(view) }
        super.sendEvent(event)
    }
}

/// 一个工作台窗口。只呈现布局，不持有面板内容。
@MainActor
final class WorkbenchWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let layoutID: UUID
    let tiles: TileView
    let tabs: TabBar
    private unowned let workbench: WorkbenchController
    private var observation: NSKeyValueObservation?
    /// 布局变化正在调整视图层级，此时的焦点变化不代表用户操作。
    private var isRendering = false

    init(layout: WindowLayout, workbench: WorkbenchController, empty: NSView?) {
        layoutID = layout.id
        self.workbench = workbench
        tiles = TileView(workbench: workbench, empty: empty)
        tabs = TabBar(window: layout.id, workbench: workbench)
        let window = ClickTrackingWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                         backing: .buffered, defer: true)
        let content = NSView()
        let backdrop = TabStripBackdrop()
        content.addSubview(backdrop)
        content.addSubview(tiles)
        window.contentView = content
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.toolbarStyle = .unifiedCompact
        // 名称已显示在标签中，窗口标题只用于“窗口”菜单和辅助功能。
        window.titleVisibility = .hidden
        // 标签栏底色由 `TabStripBackdrop` 绘制，当前标签与下方内容连成一片。
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        super.init(window: window)
        if let frame = layout.frame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
            window.setFrame(frame, display: false)
        } else {
            window.center()
        }
        let toolbar = NSToolbar(identifier: "workbench")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.delegate = self
        // 内容铺满整个窗口，标题栏和工具栏会盖住顶部，因此以系统给出的可用范围为上边界。
        tiles.translatesAutoresizingMaskIntoConstraints = false
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        let top = (window.contentLayoutGuide as? NSLayoutGuide)?.topAnchor ?? content.topAnchor
        NSLayoutConstraint.activate([
            tiles.topAnchor.constraint(equalTo: top), tiles.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            tiles.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tiles.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: content.topAnchor), backdrop.bottomAnchor.constraint(equalTo: top),
            backdrop.leadingAnchor.constraint(equalTo: content.leadingAnchor), backdrop.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        window.onMouseDown = { [weak self] in
            if let id = Self.panel(containing: $0) { self?.workbench.focusChanged(id) }
        }
        observation = window.observe(\.firstResponder) { [weak self] _, _ in MainActor.assumeIsolated { self?.responderChanged() } }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func render(_ layout: WindowLayout, panelView: (UUID) -> PanelView?) {
        guard let window else { return }
        let tab = layout.active
        isRendering = true
        tiles.show(tab, views: Dictionary(uniqueKeysWithValues: layout.panels.compactMap { panel in panelView(panel.id).map { (panel.id, $0) } }))
        for panel in tab.panels { panelView(panel.id)?.update(isFocused: panel.id == tab.focused, isZoomed: panel.id == tab.zoomed, isAlone: tab.visible?.panels.count == 1) }
        window.contentMinSize = minimumSize(tab, in: window)
        renderTitles(layout)
        if let focused = tab.focused.flatMap(panelView) {
            let responder = window.firstResponder as? NSView
            if responder.flatMap(Self.panel) != tab.focused || responder?.isHiddenOrHasHiddenAncestor == true {
                window.makeFirstResponder(focused.content.focusView)
                if (window.firstResponder as? NSView).flatMap(Self.panel) != tab.focused { window.makeFirstResponder(focused) }
            }
        } else {
            // 空标签页的打开列表直接接收方向键和回车。
            let responder = window.firstResponder as? NSView
            if tiles.empty.map({ responder?.isDescendant(of: $0) == true }) != true { window.makeFirstResponder(tiles.empty) }
        }
        isRendering = false
    }

    func renderTitles(_ layout: WindowLayout) {
        window?.title = workbench.title(ofWindow: layout)
        tabs.show(layout.tabs.map { workbench.tabItem($0, isActive: $0.id == layout.activeTab) }, canAddPanel: layout.active.root != nil)
    }

    private func minimumSize(_ tab: TabLayout, in window: NSWindow) -> NSSize {
        let tiles = tab.visible?.minimumSize(panel: TileMetrics.manualMinimum, gap: TileMetrics.gap) ?? .zero
        // 内容再多也不要求超过常见屏幕的尺寸，此时按比例压缩。
        let chrome = (window.contentView?.frame.height ?? 0) - window.contentLayoutRect.height, margin = TileMetrics.gap * 2
        return NSSize(width: min(900, max(420, tiles.width + margin)), height: min(560, max(260, tiles.height + margin)) + max(0, chrome))
    }

    private static func panel(containing view: NSView) -> UUID? {
        var view: NSView? = view
        while let current = view {
            if let panel = current as? PanelView { return panel.panelID }
            view = current.superview
        }
        return nil
    }

    private func responderChanged() {
        guard !isRendering, let id = (window?.firstResponder as? NSView).flatMap(Self.panel) else { return }
        workbench.focusChanged(id)
    }

    func windowDidBecomeKey(_ notification: Notification) { workbench.windowBecameKey(layoutID) }
    func windowDidEndLiveResize(_ notification: Notification) { reportFrame() }
    func windowDidMove(_ notification: Notification) { reportFrame() }
    private func reportFrame() { if let window { workbench.frameChanged(window.frame, window: layoutID) } }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        workbench.requestCloseWindow(layoutID)
        return false
    }

    private static let tabsItem = NSToolbarItem.Identifier("tabs")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.tabsItem] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.tabsItem] }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == Self.tabsItem else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "标签页"
        item.view = tabs
        // 标签自带底色，不需要系统再加一层按钮外框。
        item.isBordered = false
        item.visibilityPriority = .user
        return item
    }
}
