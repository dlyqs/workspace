import AppKit
import WorkspaceCore

extension NSPasteboard.PasteboardType {
    static let workspacePanel = NSPasteboard.PasteboardType("app.workspace.panel")
}

/// 执行闭包的菜单项。
final class ActionItem: NSMenuItem {
    @MainActor private final class Handler: NSObject {
        let perform: @MainActor () -> Void
        init(_ perform: @escaping @MainActor () -> Void) { self.perform = perform }
        @objc func run() { perform() }
    }

    /// 菜单项不持有 target。
    private let handler: Handler

    @MainActor init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command, isOn: Bool = false, perform: @escaping @MainActor () -> Void) {
        handler = Handler(perform)
        super.init(title: title, action: #selector(Handler.run), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        target = handler
        state = isOn ? .on : .off
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
}

private extension ProjectArrangement {
    /// 所有图示使用同一轮廓，竖线只延伸到下方终端上沿。
    @MainActor var icon: NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 14), flipped: true) { _ in
            NSColor.black.setStroke()
            let path = NSBezierPath(roundedRect: NSRect(x: 0.75, y: 1.25, width: 14.5, height: 11.5), xRadius: 2, yRadius: 2)
            path.lineWidth = 1.25
            if hasTerminal {
                path.move(to: NSPoint(x: 1, y: 8.5))
                path.line(to: NSPoint(x: 15, y: 8.5))
            }
            if comparesFiles {
                path.move(to: NSPoint(x: 8.5, y: 1.5))
                path.line(to: NSPoint(x: 8.5, y: hasTerminal ? 8.5 : 12.5))
            }
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// 面板标题栏，也是拖动手柄。空间不足时依次隐藏分支、把视图切换变成菜单、隐藏状态文字，关闭按钮始终可见。
final class PanelHeader: NSView, NSDraggingSource {
    static let height: CGFloat = 30
    private static let dragDistance: CGFloat = 5

    /// 各宽度下保留的内容。
    struct Fit: Equatable {
        var branch, segments, statusText, buttons: Bool
        init(width: CGFloat) {
            branch = width >= 540
            segments = width >= 400
            statusText = width >= 330
            buttons = width >= 170
        }
    }

    private var tools: RegionPicker?
    var global = false {
        didSet {
            titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
            let picker = RegionPicker()
            picker.select = { [weak self] in self?.views?.select($0) }
            addSubview(picker)
            tools = picker
            segments.isHidden = true
            branchButton.font = .systemFont(ofSize: 12)
            searchButton.image = NSImage(systemSymbolName: "doc.text.magnifyingglass", accessibilityDescription: "在项目中查找文件")
        }
    }
    var localOnly = false { didSet { if oldValue != localOnly { presentation = nil; arrange() } } }
    private struct Presentation: Equatable {
        var title, symbol: String
        var status, action: String?
        var level: PanelStatus.Level?
        var available: [ProjectView]?
        var current: ProjectView?
        var visible: Set<ProjectView>?
        var pinned: Bool?
        var layout: ProjectArrangement?
        var layouts: [ProjectArrangement]?
        var branch: String?
    }
    private var presentation: Presentation?
    var panelID = UUID()
    var onZoom: (() -> Void)?
    var onFindFile: (() -> Void)?
    let layoutButton = PanelHeader.iconButton("rectangle.split.1x2", "布局")
    let searchButton = PanelHeader.iconButton("magnifyingglass", "在项目中查找文件（⌥⌘O）")
    var onDrag: ((_ isActive: Bool, _ succeeded: Bool) -> Void)?
    var makeMenu: (() -> NSMenu)?
    let closeButton = PanelHeader.iconButton("xmark", "关闭面板")
    let zoomButton = PanelHeader.iconButton("arrow.up.left.and.arrow.down.right", "放大")
    let menuButton = PanelHeader.iconButton("ellipsis", "面板菜单")
    let actionButton = NSButton()
    let segments = NSSegmentedControl()
    let viewsButton = PanelHeader.chip("chevron.down")
    let branchButton = PanelHeader.chip("arrow.triangle.branch")
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let areaLabel = NSTextField(labelWithString: "")
    private let pinIcon = NSImageView(image: NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "已固定")!)
    private let statusIcon = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private var status: PanelStatus?
    private var views: PanelViews?
    private var pressed: NSPoint?
    private var zoomed = false
    private var focused = false

    private func describePanel() {
        let region = views.map { ($0.isPinned ? "固定区域，" : "输入区域，") + $0.current.title }
        let description = [focused ? "当前面板" : nil, titleLabel.stringValue, region, status?.text, status?.action?.title]
            .compactMap { $0 }.joined(separator: "，")
        setAccessibilityLabel(description)
        menuButton.toolTip = "面板菜单，" + description
    }

    init() {
        super.init(frame: .zero)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        areaLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        areaLabel.textColor = .labelColor
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.textColor = .labelColor
        icon.contentTintColor = .secondaryLabelColor
        pinIcon.contentTintColor = .secondaryLabelColor
        pinIcon.symbolConfiguration = .init(pointSize: 10, weight: .regular)
        actionButton.bezelStyle = .accessoryBarAction
        actionButton.controlSize = .small
        actionButton.font = .systemFont(ofSize: 11)
        actionButton.refusesFirstResponder = true
        segments.controlSize = .small
        segments.font = .systemFont(ofSize: 11)
        segments.trackingMode = .selectOne
        segments.refusesFirstResponder = true
        segments.setAccessibilityLabel("视图")
        for (control, action) in [(layoutButton, #selector(popLayouts)), (searchButton, #selector(findFile)), (segments, #selector(selectSegment)), (viewsButton, #selector(popViews)), (branchButton, #selector(popBranches)),
                                  (menuButton, #selector(popMenu)), (zoomButton, #selector(zoom)), (actionButton, #selector(performStatusAction))] as [(NSControl, Selector)] {
            control.target = self
            control.action = action
        }
        [icon, titleLabel, areaLabel, layoutButton, searchButton, segments, viewsButton, pinIcon, branchButton, statusIcon, statusLabel, actionButton, menuButton, zoomButton, closeButton].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private static func iconButton(_ symbol: String, _ label: String) -> NSButton {
        let button = NSButton()
        button.title = ""
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.refusesFirstResponder = true
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    private static func chip(_ symbol: String) -> NSButton {
        let button = NSButton()
        button.bezelStyle = .accessoryBarAction
        button.controlSize = .small
        button.font = .systemFont(ofSize: 11)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = symbol == "chevron.down" ? .imageTrailing : .imageLeading
        button.symbolConfiguration = .init(pointSize: 9, weight: .medium)
        button.lineBreakMode = .byTruncatingMiddle
        button.refusesFirstResponder = true
        return button
    }

    func unbindActions(reset: Bool = false) {
        if reset { presentation = nil }
        views = nil
        status = nil
    }

    func update(_ content: any PanelContent, title: String? = nil) {
        status = content.status
        let previousLayout = presentation?.layout
        views = content.views
        let name = title ?? content.title
        let next = Presentation(title: name, symbol: content.symbol, status: status?.text, action: status?.action?.title,
                                level: status?.level, available: views?.available, current: views?.current, visible: views?.visible,
                                pinned: views?.isPinned, layout: views?.arrangement, layouts: views?.layouts, branch: views?.branch)
        // 即使文案相同，操作闭包也必须指向刚选中的面板。
        guard presentation != next else { return }
        if presentation?.symbol != next.symbol { icon.image = NSImage(systemSymbolName: next.symbol, accessibilityDescription: nil) }
        presentation = next
        closeButton.toolTip = "关闭面板“\(name)”（⌘W）"
        if titleLabel.stringValue != name {
            titleLabel.stringValue = name
            titleLabel.toolTip = name
        }
        if statusLabel.toolTip != status?.text || actionButton.title != (status?.action?.title ?? "") {
            statusLabel.stringValue = status?.text ?? ""
            statusLabel.toolTip = status?.text
            statusIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: status?.text)
            statusIcon.toolTip = status?.text
            actionButton.title = status?.action?.title ?? ""
        }
        statusIcon.contentTintColor = status?.level == .problem ? .systemRed : .labelColor
        if let views {
            let also = views.available.filter { $0 != views.current && views.visible.contains($0) }
            let summary = "输入区域，\(views.current.title)" + (also.isEmpty ? "" : "，同时显示，" + also.map(\.title).joined(separator: "、"))
            segments.setAccessibilityLabel(summary)
            if let tools {
                tools.update(views)
            } else if !localOnly {
                if segments.segmentCount != views.available.count { segments.segmentCount = views.available.count }
                for (index, view) in views.available.enumerated() {
                    let label = also.contains(view) ? "· \(view.title)" : view.title
                    if segments.label(forSegment: index) != label { segments.setLabel(label, forSegment: index) }
                    let state = view == views.current ? "当前输入" : also.contains(view) ? "同时显示" : "切换到"
                    segments.setToolTip("\(state)\(view.title)（⌥⌘\(index + 1)）", forSegment: index)
                }
                segments.selectedSegment = views.available.firstIndex(of: views.current) ?? -1
            }
            if areaLabel.stringValue != views.current.title { areaLabel.stringValue = views.current.title }
            areaLabel.toolTip = summary
            let label = views.current.title + (also.isEmpty ? "" : " +\(also.count)")
            if viewsButton.title != label { viewsButton.title = label }
            viewsButton.setAccessibilityLabel("切换区域，" + summary)
            viewsButton.toolTip = summary
            layoutButton.toolTip = "布局，" + views.arrangement.title
            layoutButton.setAccessibilityLabel(layoutButton.toolTip)
            if previousLayout != views.arrangement { layoutButton.image = views.arrangement.icon }
            if branchButton.title != (views.branch ?? "") { branchButton.title = views.branch ?? "" }
            branchButton.setAccessibilityLabel(views.branch.map { "分支，\($0)" })
            branchButton.toolTip = views.branch.map { "分支：\($0)" }
            pinIcon.toolTip = "已固定为\(views.current.title)"
        }
        describePanel()
        arrange()
    }

    func update(isFocused: Bool, isZoomed: Bool, hiddenCount: Int = 0) {
        if isFocused != focused {
            focused = isFocused
            describePanel()
            titleLabel.textColor = .labelColor
        }
        let label = isZoomed ? "还原，已隐藏 \(hiddenCount) 个面板（⇧⌘↩）" : "放大面板（⇧⌘↩）"
        guard zoomButton.toolTip != label else { return }
        zoomButton.image = NSImage(systemSymbolName: isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", accessibilityDescription: label)
        zoomButton.title = isZoomed ? " 还原 · 隐藏 \(hiddenCount)" : ""
        zoomButton.font = .systemFont(ofSize: 11, weight: .medium)
        zoomed = isZoomed
        zoomButton.toolTip = label
        zoomButton.setAccessibilityLabel(label)
        arrange()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        arrange()
    }

    /// 从两端向中间排列，空间不够时先截短名称，再截短状态，最后省去中间的控件。
    private func arrange() {
        guard bounds.width > 0 else { return }
        let fit = Fit(width: bounds.width), canSwitch = (views?.available.count ?? 0) > 1
        let isPinned = views?.isPinned == true, needsIcon = status.map { $0.level != .normal } ?? false
        var right = bounds.width - 6
        func trailing(_ view: NSView, _ isShown: Bool, width: CGFloat = 22) {
            view.isHidden = !isShown
            guard isShown else { return }
            right -= width
            place(view, x: right, width: width, height: 22)
        }
        trailing(closeButton, !global)
        let showSummary = zoomed && bounds.width >= 300
        zoomButton.imagePosition = showSummary ? .imageLeading : .imageOnly
        trailing(zoomButton, fit.buttons && (!global || zoomed), width: showSummary ? max(96, ceil(zoomButton.fittingSize.width) + 6) : 22)
        trailing(menuButton, bounds.width >= 120)
        trailing(layoutButton, !localOnly && !isPinned && views?.layouts.isEmpty == false && bounds.width >= 200)
        trailing(searchButton, !localOnly && views != nil && bounds.width >= (global ? 500 : 240))

        var items: [(view: NSView, width: CGFloat, height: CGFloat)] = []
        func middle(_ view: NSView, _ isShown: Bool, width: CGFloat? = nil, height: CGFloat = 20) {
            view.isHidden = !isShown
            if isShown { items.append((view, width ?? ceil(view.fittingSize.width), height)) }
        }
        // 极窄时用区域名称代替切换器，保留告警和菜单。
        let compact = localOnly || bounds.width < (global ? 206 : 270) || (showSummary && bounds.width < 370)
        icon.isHidden = compact
        middle(areaLabel, views != nil && (compact || isPinned || !canSwitch), height: 16)
        middle(statusIcon, needsIcon, width: 14, height: 14)
        middle(pinIcon, isPinned && !compact, width: 12, height: 14)
        let selector: NSView = tools ?? segments
        middle(selector, !localOnly && canSwitch && !isPinned && fit.segments, height: global ? 30 : 20)
        middle(viewsButton, canSwitch && !isPinned && !fit.segments && !compact)
        middle(branchButton, !localOnly && views?.branch != nil && fit.branch, width: views?.branch == nil ? 0 : min(150, ceil(branchButton.fittingSize.width)))
        middle(actionButton, status?.action != nil)
        middle(statusLabel, status != nil && fit.statusText, height: 14)

        let gap: CGFloat = compact ? 4 : 6, start: CGFloat = compact ? 6 : 10 + 16 + gap, available = right - gap - start
        let titleWidth = ceil(titleLabel.fittingSize.width), least = min(titleWidth, bounds.width < 150 ? 16 : 36)
        func used() -> CGFloat { items.reduce(0) { $0 + $1.width + gap } }
        if let index = items.firstIndex(where: { $0.view === statusLabel }), used() + least > available {
            items[index].width = max(0, items[index].width - (used() + least - available))
            if items[index].width < 24 { statusLabel.isHidden = true; items.remove(at: index) }
        }
        while used() + least > available, let last = items.popLast() {
            last.view.isHidden = true
            if last.view === selector || last.view === viewsButton {
                middle(areaLabel, true, height: 16)
            }
        }
        if let warning = items.firstIndex(where: { $0.view === statusIcon }),
           let action = items.firstIndex(where: { $0.view === actionButton }) {
            items.insert(items.remove(at: warning), at: action - 1)
        }
        place(icon, x: 10, width: 16, height: 16)
        let title = max(0, min(titleWidth, available - used()))
        place(titleLabel, x: start, width: title, height: 16)
        if global, let branch = items.firstIndex(where: { $0.view === branchButton }), let tools = items.firstIndex(where: { $0.view === selector }) {
            items.swapAt(branch, tools)
        }
        var x = start + title + gap
        // 状态文字与其操作相邻，操作排在后面。
        if let action = items.firstIndex(where: { $0.view === actionButton }), let text = items.firstIndex(where: { $0.view === statusLabel }) { items.swapAt(action, text) }
        for item in items {
            if global && item.view === selector && items.last?.view === selector {
                x = max(x, min(right - item.width - gap, (bounds.width - item.width) / 2 + 42))
            }
            place(item.view, x: x, width: item.width, height: item.height)
            x += item.width + gap
        }
    }

    private func place(_ view: NSView, x: CGFloat, width: CGFloat, height: CGFloat) {
        view.frame = NSRect(x: x, y: ((Self.height - height) / 2).rounded(), width: width, height: height)
    }

    // MARK: 操作

    @objc private func selectSegment() {
        guard let views, views.available.indices.contains(segments.selectedSegment) else { return }
        views.select(views.available[segments.selectedSegment])
    }

    static func layoutMenu(_ views: PanelViews) -> NSMenu {
        let menu = NSMenu(title: "布局")
        for mode in views.layouts {
            let item = ActionItem(mode.title, isOn: mode == views.arrangement) { views.arrange(mode) }
            item.image = mode.icon
            menu.addItem(item)
        }
        return menu
    }

    @objc private func popLayouts() {
        if let views { pop(Self.layoutMenu(views), from: layoutButton) }
    }

    @objc private func popViews() {
        guard let views else { return }
        let menu = NSMenu()
        for (index, view) in views.available.enumerated() {
            menu.addItem(ActionItem(view.title, key: "\(index + 1)", modifiers: [.command, .option], isOn: view == views.current) { views.select(view) })
        }
        pop(menu, from: viewsButton)
    }

    @objc private func popBranches() { views?.showBranches(branchButton) }
    @objc private func popMenu() { if let menu = makeMenu?() { pop(menu, from: menuButton) } }
    @objc private func findFile() { onFindFile?() }
    @objc private func zoom() { onZoom?() }
    @objc private func performStatusAction() { status?.action?.perform() }

    private func pop(_ menu: NSMenu, from view: NSView) { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view) }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }

    // MARK: 拖动

    override func mouseDown(with event: NSEvent) {
        if global && convert(event.locationInWindow, from: nil).x > titleLabel.frame.maxX {
            window?.performDrag(with: event)
            return
        }
        pressed = event.locationInWindow
        if event.clickCount == 2 { pressed = nil; onZoom?() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressed, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= Self.dragDistance else { return }
        pressed = nil
        let item = NSPasteboardItem()
        item.setString(panelID.uuidString, forType: .workspacePanel)
        let dragged = NSDraggingItem(pasteboardWriter: item)
        dragged.setDraggingFrame(bounds, contents: snapshot())
        beginDraggingSession(with: [dragged], event: event, source: self)
        onDrag?(true, false)
    }

    override func mouseUp(with event: NSEvent) { pressed = nil }

    private func snapshot() -> NSImage? {
        guard let representation = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: representation)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(representation)
        return image
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    /// 按 Esc 或放在无效位置时 `operation` 为空。
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDrag?(false, operation != [])
    }
}
