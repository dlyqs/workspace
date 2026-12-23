import AppKit
import WorkspaceCore

/// 一个工作台窗口。只呈现布局，不持有面板内容。
@MainActor
final class WorkbenchWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let layoutID: UUID
    private unowned let workbench: WorkbenchController
    private let splitController = NSSplitViewController()
    private let sidebarItem: NSSplitViewItem
    private let host = NSView()
    private let toolbarView: NSView?
    private var rendered: LayoutNode?
    private var splits: [UUID: SplitView] = [:]
    private var observations: [NSKeyValueObservation] = []
    /// 布局变化正在调整视图层级，此时的焦点变化不代表用户操作。
    private var isRendering = false

    init(layout: WindowLayout, workbench: WorkbenchController, sidebar: NSView, toolbarView: NSView? = nil) {
        layoutID = layout.id
        self.toolbarView = toolbarView
        self.workbench = workbench
        let sidebarController = NSViewController()
        sidebarController.view = sidebar
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarController)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 320
        // 空间不足时优先收起侧栏，再压缩面板。
        sidebarItem.collapseBehavior = .preferResizingSplitViewWithFixedSiblings
        let contentController = NSViewController()
        contentController.view = host
        let contentItem = NSSplitViewItem(viewController: contentController)
        contentItem.minimumThickness = PanelMetrics.minimumSize.width
        splitController.addSplitViewItem(sidebarItem)
        splitController.addSplitViewItem(contentItem)
        splitController.minimumThicknessForInlineSidebars = 700

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: true)
        window.contentViewController = splitController
        window.setContentSize(NSSize(width: 1100, height: 700))
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.toolbarStyle = .unifiedCompact
        super.init(window: window)
        if let frame = layout.frame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
            window.setFrame(frame, display: false)
        } else {
            window.center()
        }
        sidebarItem.isCollapsed = layout.sidebarCollapsed
        let toolbar = NSToolbar(identifier: "workbench")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.delegate = self
        observations = [
            window.observe(\.firstResponder) { [weak self] _, _ in MainActor.assumeIsolated { self?.responderChanged() } },
            sidebarItem.observe(\.isCollapsed) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.workbench.sidebarChanged(window: self.layoutID, collapsed: self.sidebarItem.isCollapsed)
                }
            },
        ]
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func render(_ layout: WindowLayout, panelView: (UUID) -> PanelView?) {
        let visible = layout.zoomed.flatMap { id in layout.root.panels.first { $0.id == id } }.map(LayoutNode.panel) ?? layout.root
        if let rendered, rendered.hasSameStructure(as: visible) {
            applyFractions(visible)
        } else {
            isRendering = true
            splits = [:]
            if let view = build(visible, panelView: panelView) {
                host.subviews.forEach { $0.removeFromSuperview() }
                view.frame = host.bounds
                view.autoresizingMask = [.width, .height]
                host.addSubview(view)
            }
            isRendering = false
        }
        rendered = visible
        let minimum = visible.minimumSize(panel: PanelMetrics.minimumSize, divider: PanelMetrics.divider)
        window?.contentMinSize = NSSize(width: max(420, minimum.width), height: max(260, minimum.height + 52))
        for panel in layout.root.panels { panelView(panel.id)?.setFocused(panel.id == layout.focused) }
        if let focused = panelView(layout.focused) {
            window?.title = focused.content.title
            if focusedPanelID != layout.focused { window?.makeFirstResponder(focused.content.focusView) }
        }
    }

    private func build(_ node: LayoutNode, panelView: (UUID) -> PanelView?) -> NSView? {
        switch node {
        case let .panel(panel): return panelView(panel.id)
        case let .split(split):
            let children = split.children.compactMap { build($0, panelView: panelView) }
            guard children.count == split.children.count else { return nil }
            children.forEach { $0.autoresizingMask = [] }
            let view = SplitView(split: split, children: children) { [weak workbench] in
                workbench?.fractionsChanged($0, split: split.id)
            }
            splits[split.id] = view
            return view
        }
    }

    private func applyFractions(_ node: LayoutNode) {
        guard case let .split(split) = node else { return }
        splits[split.id]?.apply(split.fractions)
        split.children.forEach(applyFractions)
    }

    private var focusedPanelID: UUID? {
        var view = window?.firstResponder as? NSView
        while let current = view {
            if let panel = current as? PanelView { return panel.panelID }
            view = current.superview
        }
        return nil
    }

    private func responderChanged() {
        guard !isRendering, let id = focusedPanelID else { return }
        workbench.focusChanged(id)
    }

    func toggleSidebar() { splitController.toggleSidebar(nil) }

    func windowDidBecomeKey(_ notification: Notification) { workbench.windowBecameKey(layoutID) }
    func windowDidEndLiveResize(_ notification: Notification) { reportFrame() }
    func windowDidMove(_ notification: Notification) { reportFrame() }
    private func reportFrame() { if let window { workbench.frameChanged(window.frame, window: layoutID) } }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        workbench.requestCloseWindow(layoutID)
        return false
    }

    private enum Item {
        static let newTerminal = NSToolbarItem.Identifier("newTerminal")
        static let splitRight = NSToolbarItem.Identifier("splitRight")
        static let splitDown = NSToolbarItem.Identifier("splitDown")
        static let project = NSToolbarItem.Identifier("project")
        static let zoom = NSToolbarItem.Identifier("zoom")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator] + (toolbarView == nil ? [] : [Item.project]) + [.flexibleSpace, Item.splitRight, Item.splitDown, Item.zoom, Item.newTerminal]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if identifier == Item.project {
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "项目与分支"
            item.view = toolbarView
            // 空间不足时先收起分屏按钮。
            item.visibilityPriority = .high
            return item
        }
        let details: (String, String, Selector)? = switch identifier {
        case Item.newTerminal: ("新建终端", "plus", #selector(WorkbenchController.newTerminal(_:)))
        case Item.splitRight: ("向右分屏", "rectangle.split.2x1", #selector(WorkbenchController.splitRight(_:)))
        case Item.splitDown: ("向下分屏", "rectangle.split.1x2", #selector(WorkbenchController.splitDown(_:)))
        case Item.zoom: ("放大或还原面板", "arrow.up.left.and.arrow.down.right", #selector(WorkbenchController.toggleZoom(_:)))
        default: nil
        }
        guard let details else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = details.0
        item.toolTip = details.0
        item.image = NSImage(systemSymbolName: details.1, accessibilityDescription: details.0)
        item.isBordered = true
        item.target = workbench
        item.action = details.2
        return item
    }
}
