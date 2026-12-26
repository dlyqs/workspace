import AppKit
import WorkspaceCore

private let tabDrag = NSPasteboard.PasteboardType("app.workspace.window-tab")

/// 使用稳定布局顺序。行、标题与徽标各自命中，更新仓库状态不重建列表。
final class WindowSidebar: NSView {
    private unowned let desk: WorkbenchController
    private let id: UUID
    private let title = NSTextField(labelWithString: "当前窗口")
    private let all = HoverButton(label: "全部标签", toolTip: "搜索本窗口的标签和面板")
    private let folder = HoverButton(label: "打开项目", toolTip: "打开项目到新标签页")
    private let scroll = NSScrollView()
    private let list = SidebarList()
    private var rows = [UUID: SidebarRow]()
    private var order = [UUID]()
    private var collapsed = Set<UUID>()
    private var selected: UUID?
    private var revealSelection = false
    private var hover: (id: UUID, since: ContinuousClock.Instant)?
    var dismiss: (() -> Void)?
    override var isFlipped: Bool { true }

    init(desk: WorkbenchController, id: UUID) {
        self.desk = desk
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .labelColor
        all.image = NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "全部标签")
        all.target = self
        all.action = #selector(openList)
        folder.image = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: nil)
        folder.imagePosition = .imageLeading
        folder.contentTintColor = .labelColor
        folder.title = "  打开项目…"
        folder.alignment = .left
        folder.target = self
        folder.action = #selector(openProject)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = list
        [title, all, scroll, folder].forEach(addSubview)
        registerForDraggedTypes([.workspacePanel, tabDrag])
        setAccessibilityRole(.group)
        setAccessibilityLabel("窗口导航")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    @objc private func openProject() { dismiss?(); desk.openFolder?() }
    @objc private func openList() { dismiss?(); desk.showAllTabs(in: id) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.035).setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
    }

    func update(_ layout: WindowLayout) {
        var keys = [UUID]()
        var active: UUID?
        func display(_ tab: TabLayout, panel: PanelDescriptor?) {
            let parent = panel == nil
            let key = panel?.id ?? tab.id
            keys.append(key)
            let row = rows[key] ?? SidebarRow()
            if rows[key] == nil {
                rows[key] = row
                list.addSubview(row)
            }
            let item = desk.tabItem(tab, isActive: layout.activeTab == tab.id)
            let multiple = tab.panels.count > 1
            let target = panel ?? (multiple ? nil : tab.panels.first)
            let badge = target.flatMap { desk.projectBadge?($0.id) }
            let name = panel.map(desk.panelTitle) ?? item.title
            let current = item.isActive && (parent || tab.focused == key)
            if current { active = key }
            let symbol = target.flatMap { desk.content($0.id)?.symbol } ?? item.symbol
            let area = panel.flatMap { desk.content($0.id)?.views?.current.title }
            let zoom = panel.flatMap { child in tab.zoomed.map { $0 == child.id ? "已放大" : "切换放大" } }
            let text = [name, area, zoom].compactMap { $0 }.joined(separator: " · ")
            let tabID = tab.id
            row.update(title: text, symbol: symbol, active: current, marked: item.isMarked && parent,
                       tab: tabID, child: !parent, expanded: multiple && parent ? !collapsed.contains(tabID) : nil, badge: badge)
            row.select = { [weak self] in
                guard let self else { return }
                dismiss?()
                if parent { desk.activateTab(tabID) } else { desk.reveal(key) }
            }
            row.openBadge = { [weak self] in
                guard let self, let target else { return }
                dismiss?()
                desk.openChanges?(target.id)
            }
            row.expand = { [weak self] in
                guard let self, let layout = desk.layout.window(id) else { return }
                if collapsed.remove(tabID) == nil { collapsed.insert(tabID) }
                update(layout)
            }
            row.makeMenu = { [weak self] in self?.menu(tab: tabID, panel: panel?.id) }
        }
        for tab in layout.tabs {
            display(tab, panel: nil)
            if tab.panels.count > 1 && !collapsed.contains(tab.id) {
                for panel in tab.panels { display(tab, panel: panel) }
            }
        }
        let removed = Set(rows.keys).subtracting(keys)
        for key in removed { rows.removeValue(forKey: key)?.removeFromSuperview() }
        if order != keys || selected != active {
            let changed = order != keys
            order = keys
            selected = active
            if changed || active.flatMap({ rows[$0] }).map({ !$0.visibleRect.contains($0.bounds) }) == true {
                revealSelection = true
                needsLayout = true
            }
        }
        folder.isHidden = desk.openFolder == nil
    }

    private func menu(tab: UUID, panel: UUID?) -> NSMenu? {
        if let panel {
            if desk.content(panel) != nil { return desk.menu(for: panel) }
            let menu = NSMenu()
            menu.addItem(ActionItem("切换到此面板") { [weak self] in
                self?.dismiss?()
                self?.desk.reveal(panel)
            })
            return menu
        }
        guard let item = desk.layout.tab(tab) else { return nil }
        let menu = NSMenu()
        menu.addItem(ActionItem("重命名…") { [weak self] in self?.rename(tab) })
        menu.addItem(ActionItem("关闭标签页“\(desk.tabTitle(item))”") { [weak desk] in desk?.requestCloseTab(tab) })
        return menu
    }

    private func rename(_ tab: UUID) {
        guard let window, let item = desk.layout.tab(tab) else { return }
        let prompt = NSAlert()
        prompt.messageText = "重命名标签页"
        let name = NSTextField(string: desk.tabTitle(item))
        name.placeholderString = "留空使用默认名称"
        name.frame.size = NSSize(width: 240, height: 24)
        prompt.accessoryView = name
        prompt.addButton(withTitle: "确定")
        prompt.addButton(withTitle: "取消")
        prompt.window.initialFirstResponder = name
        prompt.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertFirstButtonReturn, let self, desk.layout.window(ofTab: tab)?.id == id else { return }
            desk.renameTab(tab, to: name.stringValue)
        }
    }

    override func layout() {
        super.layout()
        title.frame = NSRect(x: 18, y: 14, width: 104, height: 18)
        all.frame = NSRect(x: bounds.width - 42, y: 7, width: 32, height: 28)
        folder.frame = NSRect(x: 16, y: bounds.height - 46, width: bounds.width - 32, height: 34)
        scroll.frame = NSRect(x: 0, y: 44, width: bounds.width - 1, height: max(0, bounds.height - (folder.isHidden ? 48 : 96)))
        let height = NavigationMetrics.row
        list.frame.size = NSSize(width: scroll.contentSize.width, height: max(scroll.contentSize.height, CGFloat(order.count) * height))
        for (index, key) in order.enumerated() {
            rows[key]?.frame = NSRect(x: 8, y: CGFloat(index) * height, width: max(0, list.bounds.width - 16), height: height - 2)
        }
        if revealSelection, let selected, let row = rows[selected] {
            if !row.visibleRect.contains(row.bounds) { row.scrollToVisible(row.bounds) }
            revealSelection = false
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { clearTarget() }
    override func draggingEnded(_ sender: any NSDraggingInfo) { clearTarget() }
    private func clearTarget() {
        if let hover { rows[hover.id]?.targeted = false }
        hover = nil
        list.marker = nil
    }

    private func row(at point: CGPoint) -> SidebarRow? {
        guard list.visibleRect.contains(point) else { return nil }
        let index = Int(floor(point.y / NavigationMetrics.row))
        guard order.indices.contains(index) else { return nil }
        return rows[order[index]]
    }

    /// 子行随所属标签一起移动，插入线始终在整组之外。
    private func insertion(for source: SidebarRow, at point: CGPoint) -> Int? {
        guard source.superview === list, let row = row(at: point), row.tab != source.tab,
              let tabs = desk.layout.window(id)?.tabs,
              let from = tabs.firstIndex(where: { $0.id == source.tab }),
              let to = tabs.firstIndex(where: { $0.id == row.tab }),
              let first = rows[row.tab], let last = order.last(where: { rows[$0]?.tab == row.tab }).flatMap({ rows[$0] })
        else { return nil }
        let after = point.y > (first.frame.minY + last.frame.maxY) / 2
        let index = to + (after ? 1 : 0) - (from < to ? 1 : 0)
        guard index != from else { return nil }
        list.marker = after ? last.frame.maxY : first.frame.minY
        return index
    }

    func hover(at point: CGPoint, now: ContinuousClock.Instant) {
        guard let row = row(at: list.convert(point, from: self)), desk.layout.window(id)?.activeTab != row.tab else {
            clearTarget()
            return
        }
        if hover?.id != row.tab {
            clearTarget()
            rows[row.tab]?.targeted = true
            hover = (row.tab, now)
        } else if let hover, now - hover.since >= TabBar.hoverDelay {
            clearTarget()
            desk.activateTab(row.tab)
        }
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if sender.workspacePanel != nil {
            hover(at: convert(sender.draggingLocation, from: nil), now: .now)
            return []
        }
        clearTarget()
        guard let source = sender.draggingSource as? SidebarRow,
              insertion(for: source, at: list.convert(sender.draggingLocation, from: nil)) != nil else { return [] }
        return .move
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { clearTarget() }
        guard let source = sender.draggingSource as? SidebarRow, let marker = list.marker,
              let index = insertion(for: source, at: list.convert(sender.draggingLocation, from: nil)),
              list.marker == marker else { return false }
        desk.moveTab(source.tab, to: index)
        return true
    }
}

private final class SidebarList: NSView {
    override var isFlipped: Bool { true }
    var marker: CGFloat? { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        guard let marker else { return }
        NSColor.controlAccentColor.setFill()
        NSRect(x: 8, y: marker, width: bounds.width - 16, height: 2).fill()
    }
}

private final class SidebarRow: NSView, NSDraggingSource {
    private(set) var tab = UUID()
    var select: (() -> Void)?
    var expand: (() -> Void)?
    var openBadge: (() -> Void)?
    var makeMenu: (() -> NSMenu?)?
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let disclosure = HoverButton(label: "面板", toolTip: "展开面板")
    private let badge = HoverButton(label: "Git", toolTip: "查看变更")
    private var child = false
    private var active = false
    var targeted = false { didSet { needsDisplay = true } }
    private var pressed: NSPoint?
    private var value: ProjectBadge?
    private var imageName = ""
    private var expanded: Bool?
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingMiddle
        badge.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        badge.imagePosition = .imageLeading
        badge.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        badge.target = self
        badge.action = #selector(review)
        disclosure.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        disclosure.target = self
        disclosure.action = #selector(toggle)
        [icon, label, disclosure, badge].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func update(title: String, symbol: String, active: Bool, marked: Bool, tab: UUID, child: Bool, expanded: Bool?, badge value: ProjectBadge?) {
        let name = marked ? "exclamationmark.circle.fill" : symbol
        let changed = self.value != value || label.stringValue != title || imageName.isEmpty || self.child != child || self.expanded != expanded
        self.tab = tab
        guard changed || self.active != active || name != imageName else { return }
        self.active = active
        self.child = child
        self.expanded = expanded
        label.textColor = .labelColor
        icon.contentTintColor = active || marked ? .labelColor : .secondaryLabelColor
        setAccessibilityLabel((active ? "当前，" : "") + title)
        needsDisplay = true
        if name != imageName {
            icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            imageName = name
        }
        guard changed else { return }
        // 选中态只改底色、字色和焦点条，名称与徽标尺寸不变。
        label.font = .systemFont(ofSize: child ? 12 : 13, weight: .medium)
        label.stringValue = title
        disclosure.isHidden = expanded == nil
        if let expanded {
            disclosure.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
            disclosure.toolTip = expanded ? "收起面板" : "展开面板"
            disclosure.setAccessibilityLabel(disclosure.toolTip)
        }
        if self.value != value || value == nil {
            self.value = value
            badge.isHidden = value == nil
            if let value {
                badge.image = NSImage(systemSymbolName: value.symbol, accessibilityDescription: nil)
                badge.title = value.label.isEmpty ? "" : " " + value.label
                badge.setAccessibilityLabel(value.detail)
                badge.toolTip = value.detail
                badge.isEnabled = value.actionable
                badge.contentTintColor = .labelColor
            }
        }
        toolTip = [title, value?.detail].compactMap { $0 }.joined(separator: "\n")
        setAccessibilityChildren([disclosure, badge].filter { !$0.isHidden })
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let x: CGFloat = child ? 24 : 10
        icon.frame = NSRect(x: x, y: 9, width: 18, height: 18)
        let end = bounds.width - 6
        let width = badge.isHidden ? (disclosure.isHidden ? 0 : 24) : min(84, max(26, ceil(badge.fittingSize.width) + 4))
        label.frame = NSRect(x: x + 26, y: 9, width: max(0, end - x - 30 - width), height: 18)
        let action = NSRect(x: end - width, y: 4, width: width, height: 28)
        badge.frame = action
        disclosure.frame = action
    }

    override func draw(_ dirtyRect: NSRect) {
        guard targeted || active || pressed != nil else { return }
        NSColor.controlAccentColor.withAlphaComponent(targeted || pressed != nil ? 0.22 : 0.12).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        if active {
            NSColor.labelColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: 8, width: 3, height: 20), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
    @objc private func review() { openBadge?() }
    @objc private func toggle() { expand?() }
    override func accessibilityPerformPress() -> Bool { select?(); return true }
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === label || hit === icon ? self : hit
    }
    override func mouseDown(with event: NSEvent) { pressed = event.locationInWindow; needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil; needsDisplay = true }
        if pressed != nil && bounds.contains(convert(event.locationInWindow, from: nil)) { select?() }
    }
    override func mouseDragged(with event: NSEvent) {
        guard !child, let pressed, abs(pressed.y - event.locationInWindow.y) > 4 else { return }
        self.pressed = nil
        needsDisplay = true
        let item = NSPasteboardItem()
        item.setString(tab.uuidString, forType: tabDrag)
        let drag = NSDraggingItem(pasteboardWriter: item)
        let image = bitmapImageRepForCachingDisplay(in: bounds)
        if let image { cacheDisplay(in: bounds, to: image) }
        drag.setDraggingFrame(bounds, contents: image?.cgImage)
        beginDraggingSession(with: [drag], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}
