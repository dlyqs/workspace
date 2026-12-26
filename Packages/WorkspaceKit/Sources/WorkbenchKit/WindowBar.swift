import AppKit
import WorkspaceCore

/// 同一 NSToolbarItem 在横向标签和全局工具栏之间切换。保留系统标题栏与拖动区。
final class WindowBar: NSView {
    private unowned let desk: WorkbenchController
    private let id: UUID
    let tabs: TabBar
    private(set) var header = PanelHeader()
    private var previousProject: UUID?
    private var spareHeader: PanelHeader?
    let sidebar = HoverButton(label: "收起窗口侧栏", toolTip: "收起窗口侧栏")
    private let back = HoverButton(label: "后退到上一位置", toolTip: "后退到上一位置（⌘[）")
    private let forward = HoverButton(label: "前进到下一位置", toolTip: "前进到下一位置（⌘]）")
    private let search = HoverButton(label: "搜索并打开", toolTip: "搜索并打开（⌘P）")
    private let add = HoverButton(label: "新建标签页", toolTip: "在此窗口新建标签页（⌘T）")
    private let panel = HoverButton(label: "新建面板", toolTip: "新建面板（⌥⌘N）")
    private let blank = NSTextField(labelWithString: "新标签页")
    private var project = false
    private var horizontal = false
    private var hoverStart: ContinuousClock.Instant?
    private lazy var height = heightAnchor.constraint(equalToConstant: 44)
    override var isFlipped: Bool { true }

    init(id: UUID, desk: WorkbenchController) {
        self.id = id
        self.desk = desk
        tabs = TabBar(window: id, workbench: desk)
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 44))
        install(header)
        registerForDraggedTypes([.workspacePanel])
        addSubview(blank)
        addSubview(tabs)
        for (button, icon, action) in [(sidebar, "sidebar.left", #selector(toggleSidebar)), (back, "chevron.left", #selector(previous)),
                                       (forward, "chevron.right", #selector(next)), (search, "magnifyingglass", #selector(find)),
                                       (add, "plus", #selector(newTab)), (panel, "rectangle.split.2x1", #selector(newPanel))] {
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            button.symbolConfiguration = .init(pointSize: 14, weight: .medium)
            button.target = self
            button.action = action
            addSubview(button)
        }
        blank.font = .systemFont(ofSize: 14, weight: .semibold)
        search.font = .systemFont(ofSize: 13, weight: .medium)
        search.wantsLayer = true
        search.layer?.cornerRadius = 8
        NSLayoutConstraint.activate([
            height,
            widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
            widthAnchor.constraint(lessThanOrEqualToConstant: 4000),
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func install(_ header: PanelHeader) {
        header.isHidden = true
        header.global = true
        header.onDrag = { [weak desk] in desk?.dragChanged(isActive: $0, succeeded: $1) }
        header.onFindFile = { [weak desk] in desk?.findFile(nil) }
        header.onZoom = { [weak desk] in desk?.toggleZoom(nil) }
        header.makeMenu = { [weak self, weak header] in
            guard let self, let header else { return NSMenu() }
            return desk.menu(for: header.panelID)
        }
        addSubview(header)
    }

    // 新面板沿用当前控件。两个项目第一次来回切换后才保留第二套尺寸和图标，
    // 避免首开时付出建控件的成本。隐藏控件不持有面板动作。
    private func selectHeader(_ target: UUID, betweenProjects: Bool) {
        guard header.panelID != target else { return }
        let outgoing = header.panelID
        if betweenProjects && !header.isHidden && previousProject == target {
            let next = spareHeader ?? PanelHeader()
            if spareHeader == nil { install(next) }
            header.isHidden = true
            header.unbindActions()
            spareHeader = header
            header = next
            if next.frame != spareHeader?.frame { needsLayout = true }
        }
        previousProject = betweenProjects ? outgoing : nil
        header.panelID = target
    }

    private var content: (any PanelContent)? { desk.layout.window(id)?.active.focused.flatMap(desk.content) }
    @objc private func previous() { content?.navigateReading(forward: false) }
    @objc private func next() { content?.navigateReading(forward: true) }
    @objc private func find() { desk.search(nil) }
    @objc private func newTab() { desk.newTab(in: id) }
    @objc private func newPanel() { desk.newPanel(in: id) }
    @objc private func toggleSidebar() { desk.toggleSidebar(nil) }

    // 窄窗拖面板时无需先打开侧栏。这里只展开列表，落点仍交给 TileView。
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if sender.workspacePanel != nil { hover(at: convert(sender.draggingLocation, from: nil), now: .now) }
        return []
    }
    override func draggingEnded(_ sender: any NSDraggingInfo) { hoverStart = nil }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { hoverStart = nil }

    func hover(at point: CGPoint, now: ContinuousClock.Instant) {
        guard !horizontal, sidebar.frame.contains(point), let surface = desk.surface(id), !surface.pinned else {
            hoverStart = nil
            return
        }
        guard let start = hoverStart else { hoverStart = now; return }
        if now - start >= TabBar.hoverDelay { surface.showOverlay(true) }
    }

    func showPlacement(_ destination: String) {
        tabs.showPlacement(destination)
        panel.toolTip = tabs.panelButton.toolTip
        panel.setAccessibilityLabel(tabs.panelButton.accessibilityLabel())
    }

    func show(_ window: WindowLayout) {
        let oldMode = horizontal, oldProject = project
        horizontal = desk.horizontalTabs
        if height.constant != (horizontal ? TabBar.height : 44) { height.constant = horizontal ? TabBar.height : 44 }
        tabs.isHidden = !horizontal
        if horizontal {
            tabs.show(window.tabs.map { desk.tabItem($0, isActive: $0.id == window.activeTab) }, canAddPanel: window.active.root != nil)
        }
        let tab = window.active
        let source = content
        project = source?.views != nil
        panel.isEnabled = tab.root != nil
        blank.isHidden = horizontal || source != nil
        if !blank.isHidden { blank.stringValue = desk.tabTitle(tab) }
        if !horizontal, let source, let focused = tab.focused {
            selectHeader(focused, betweenProjects: oldProject && project)
            header.isHidden = false
            header.update(isFocused: true, isZoomed: tab.zoomed != nil, hiddenCount: max(0, tab.panels.count - 1))
            if let descriptor = desk.layout.panel(focused) {
                let title = (source as? TerminalPanel)?.tabTitle ?? desk.panelTitle(descriptor)
                header.update(source, title: tab.name ?? (desk.startPanel == focused ? "Workspace" : title))
            }
            back.isEnabled = source.canNavigateReading(forward: false)
            forward.isEnabled = source.canNavigateReading(forward: true)
        } else {
            header.isHidden = true
            header.unbindActions(reset: true)
            previousProject = nil
        }
        if oldMode != horizontal || oldProject != project { needsLayout = true }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let history = !horizontal && project && w >= 312
        let full = w >= 750
        let searchWidth: CGFloat = full ? min(228, w * 0.22) : 32
        func place(_ view: NSView, x: CGFloat, width: CGFloat, visible: Bool = true) {
            view.isHidden = horizontal || !visible
            if !view.isHidden { view.frame = NSRect(x: x, y: 7, width: width, height: 30) }
        }
        place(sidebar, x: 0, width: 32)
        place(back, x: 36, width: 26, visible: history)
        place(forward, x: 62, width: 26, visible: history)
        place(add, x: w - 32, width: 32)
        let split = w >= 420
        place(panel, x: w - 66, width: 32, visible: split)
        let end = w - (split ? 80 : 40) - searchWidth
        search.imagePosition = full ? .imageLeading : .imageOnly
        search.title = full ? "  搜索并打开      ⌘P" : ""
        search.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(full ? 0.09 : 0).cgColor
        place(search, x: end, width: searchWidth, visible: w >= 240)
        let x: CGFloat = history ? 90 : 36
        header.frame = NSRect(x: x, y: 7, width: max(0, end - x - 20), height: PanelHeader.height)
        blank.frame = NSRect(x: x + 8, y: 12, width: max(0, end - x - 20), height: 20)
        if horizontal { tabs.frame = NSRect(x: 0, y: 0, width: w, height: TabBar.height) }
    }
}

/// 与普通面板共用 PanelViews。标题栏中的原生分段控件会交给系统合成，离屏时选中项不可读。
final class RegionPicker: NSView {
    private var buttons = [ProjectView: HoverButton]()
    private var current: ProjectView?
    private var regions = [ProjectView]()
    var select: ((ProjectView) -> Void)?
    override var isFlipped: Bool { true }
    override var fittingSize: NSSize { NSSize(width: CGFloat(regions.count) * 74 + 4, height: 30) }

    init() {
        super.init(frame: .zero)
        setAccessibilityRole(.group)
        setAccessibilityLabel("项目工具")
        for (target, symbol) in [(ProjectView.files, "doc.text"), (.git, "arrow.triangle.branch"), (.terminal, "terminal")] {
            let button = HoverButton(label: target.title, toolTip: target.title)
            button.title = " " + target.title
            button.imagePosition = .imageLeading
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.symbolConfiguration = .init(pointSize: 12, weight: .medium)
            button.font = .systemFont(ofSize: 13, weight: .medium)
            button.target = self
            button.action = #selector(choose(_:))
            buttons[target] = button
            addSubview(button)
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func update(_ views: PanelViews) {
        let available = [ProjectView.files, .git, .terminal].filter { views.available.contains($0) }
        let changed = regions != available || current != views.current
        regions = available
        current = views.current
        for (region, button) in buttons {
            let active = current == region
            let state = active ? "当前输入" : views.visible.contains(region) ? "同时显示" : "切换到"
            let index = ProjectView.allCases.firstIndex(of: region) ?? 0
            let hint = "\(state)\(region.title)（⌥⌘\(index + 1)）"
            if button.toolTip != hint {
                button.toolTip = hint
                button.setAccessibilityLabel(hint)
            }
            if changed {
                button.isHidden = !available.contains(region)
                button.contentTintColor = .labelColor
                button.setAccessibilityValue(active)
            }
        }
        if changed { needsLayout = true; needsDisplay = true }
    }

    @objc private func choose(_ sender: NSButton) {
        guard let region = regions.first(where: { buttons[$0] === sender }) else { return }
        select?(region)
    }
    override func layout() {
        super.layout()
        for (index, region) in regions.enumerated() {
            buttons[region]?.frame = NSRect(x: CGFloat(index) * 74 + 2, y: 2, width: 74, height: 26)
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        if let current, let button = buttons[current] {
            NSColor.controlBackgroundColor.setFill()
            NSBezierPath(roundedRect: button.frame, xRadius: 7, yRadius: 7).fill()
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: button.frame.midX - 9, y: bounds.height - 3, width: 18, height: 2), xRadius: 1, yRadius: 1).fill()
        }
    }
}
