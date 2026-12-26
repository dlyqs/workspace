import AppKit
import WorkspaceCore

/// 只观察本窗口，绝不消费事件。计时从第一次按下到第二次松开。
struct ShiftGesture {
    private var first: TimeInterval?
    private var pressed: UInt16?
    private var released = false

    mutating func observe(_ event: NSEvent) -> Bool {
        guard event.type != .mouseMoved else { return false }
        guard event.type == .flagsChanged, event.keyCode == 56 || event.keyCode == 60,
              event.modifierFlags.intersection([.command, .option, .control, .function]).isEmpty else {
            self = Self()
            return false
        }
        if let first, event.timestamp - first > 0.35 || event.timestamp < first { self = Self() }
        if event.modifierFlags.contains(.shift) {
            guard pressed == nil else { self = Self(); return false }
            first = first ?? event.timestamp
            pressed = event.keyCode
        } else if pressed == event.keyCode {
            if released { self = Self(); return true }
            released = true
            pressed = nil
        } else { self = Self() }
        return false
    }
}

/// 在事件分发前得知鼠标按在哪个面板上。内容中的按钮和勾选框不会成为第一响应者，仅靠焦点变化无法判断。
final class ClickTrackingWindow: NSWindow {
    var dismissNavigation: (() -> Bool)?
    var onMouseDown: ((NSView) -> Void)?
    var searchOwner: (() -> UUID?)?
    var onDoubleShift: (() -> Void)?
    var mouseButtonDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    var gesture = ShiftGesture()
    private var owner: UUID?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        gesture = ShiftGesture()
        return super.performKeyEquivalent(with: event)
    }

    @discardableResult
    func trackMouseDown(_ event: NSEvent) -> NSView? {
        guard event.type == .leftMouseDown || event.type == .rightMouseDown,
              let frame = contentView?.superview,
              let hit = frame.hitTest(frame.convert(event.locationInWindow, from: nil)) else { return nil }
        onMouseDown?(hit)
        return hit
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, (firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
           dismissNavigation?() == true { return }
        trackMouseDown(event)
        var trigger = false
        if event.type == .flagsChanged, let id = searchOwner?(), attachedSheet == nil,
           (firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
           !mouseButtonDown() {
            if owner != id { gesture = ShiftGesture(); owner = id }
            trigger = gesture.observe(event)
        } else if event.type != .mouseMoved { gesture = ShiftGesture() }
        // SwiftTerm 的扩展键盘协议必须先收到最后一次松开。
        super.sendEvent(event)
        if trigger, searchOwner?() == owner, attachedSheet == nil,
           (firstResponder as? NSTextInputClient)?.hasMarkedText() != true { onDoubleShift?() }
    }
}

/// 一个工作台窗口。只呈现布局，不持有面板内容。
@MainActor
final class WorkbenchWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let layoutID: UUID
    let tiles: TileView
    let bar: WindowBar
    let surface: WorkbenchSurface
    private unowned let workbench: WorkbenchController
    private var observation: NSKeyValueObservation?
    /// 布局变化正在调整视图层级，此时的焦点变化不代表用户操作。
    private var isRendering = false

    init(layout: WindowLayout, workbench: WorkbenchController, empty: NSView?) {
        layoutID = layout.id
        self.workbench = workbench
        tiles = TileView(workbench: workbench, empty: empty)
        bar = WindowBar(id: layout.id, desk: workbench)
        surface = WorkbenchSurface(desk: workbench, id: layout.id, tiles: tiles)
        let window = ClickTrackingWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                         backing: .buffered, defer: true)
        // 离屏窗口只处理合成输入，不读桌面当前的鼠标按键。
        if !workbench.showsWindows { window.mouseButtonDown = { false } }
        let content = NSView()
        let backdrop = TabStripBackdrop()
        content.addSubview(backdrop)
        content.addSubview(surface)
        window.contentView = content
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.toolbarStyle = workbench.horizontalTabs ? .unifiedCompact : .unified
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
        surface.translatesAutoresizingMaskIntoConstraints = false
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        let top = (window.contentLayoutGuide as? NSLayoutGuide)?.topAnchor ?? content.topAnchor
        NSLayoutConstraint.activate([
            surface.topAnchor.constraint(equalTo: top), surface.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            surface.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: content.topAnchor), backdrop.bottomAnchor.constraint(equalTo: top),
            backdrop.leadingAnchor.constraint(equalTo: content.leadingAnchor), backdrop.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        surface.onSidebarActionChange = { [weak bar] label in
            bar?.sidebar.toolTip = label
            bar?.sidebar.setAccessibilityLabel(label)
        }
        tiles.onPlacementChange = { [weak bar] in bar?.showPlacement($0) }
        window.dismissNavigation = { [weak surface, weak bar] in
            if bar?.tabs.cancelDrag() == true { return true }
            guard let surface, surface.overlay else { return false }
            surface.showOverlay(false)
            return true
        }
        window.onMouseDown = { [weak self] in
            guard let self else { return }
            if surface.overlay && !$0.isDescendant(of: surface.sidebar) && !$0.isDescendant(of: bar.sidebar) { surface.showOverlay(false) }
            let panel = Self.panel(containing: $0)
            self.workbench.mouseDown(in: layoutID, panel: panel)
            if let panel { workbench.content(panel)?.focusEntered($0, byClick: true) }
        }
        window.searchOwner = { [weak self, weak window, weak workbench] in
            guard let self, let window, let workbench, workbench.focusedWindow == self.layoutID,
                  workbench.doubleShiftEnabled, workbench.canFindFile,
                  let responder = window.firstResponder as? NSView,
                  Self.panel(containing: responder) == workbench.focusedPanel else { return nil }
            return workbench.focusedPanel
        }
        window.onDoubleShift = { [weak workbench] in workbench?.findFile(nil) }
        observation = window.observe(\.firstResponder) { [weak self] _, _ in MainActor.assumeIsolated { self?.responderChanged() } }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func render(_ layout: WindowLayout, panelView: (UUID) -> PanelView?) {
        guard let window else { return }
        let tab = layout.active
        let style: NSWindow.ToolbarStyle = workbench.horizontalTabs ? .unifiedCompact : .unified
        if window.toolbarStyle != style { window.toolbarStyle = style }
        isRendering = true
        let local = !workbench.horizontalTabs && window.toolbar?.isVisible == true
        let integrated = local && tab.visible?.panels.count == 1
        for panel in tab.panels {
            guard let view = panelView(panel.id) else { continue }
            view.integratedHeader = integrated
            if !integrated && view.header.localOnly != local {
                view.header.localOnly = local
                view.refresh()
            }
        }
        tiles.show(tab, views: Dictionary(uniqueKeysWithValues: layout.panels.compactMap { panel in panelView(panel.id).map { (panel.id, $0) } }))
        for panel in tab.panels { panelView(panel.id)?.update(isFocused: panel.id == tab.focused, isZoomed: panel.id == tab.zoomed, isAlone: tab.visible?.panels.count == 1, hiddenCount: tab.zoomed == panel.id ? tab.panels.count - 1 : 0) }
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
        let title = workbench.title(ofWindow: layout)
        if window?.title != title { window?.title = title }
        bar.show(layout)
        surface.refresh(layout)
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
        guard !isRendering, let responder = window?.firstResponder as? NSView,
              !responder.isHiddenOrHasHiddenAncestor, let id = Self.panel(containing: responder) else { return }
        workbench.focusChanged(id)
        workbench.content(id)?.focusEntered(responder, byClick: false)
    }

    func windowDidResignKey(_ notification: Notification) {
        (window as? ClickTrackingWindow)?.gesture = ShiftGesture()
        bar.tabs.cancelDrag()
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
        item.view = bar
        // 标签自带底色，不需要系统再加一层按钮外框。
        item.isBordered = false
        item.visibilityPriority = .user
        return item
    }
}
