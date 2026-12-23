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

    var panelID = UUID()
    var onZoom: (() -> Void)?
    var onDrag: ((_ isActive: Bool, _ succeeded: Bool) -> Void)?
    var makeMenu: (() -> NSMenu)?
    let closeButton = PanelHeader.iconButton("xmark", "关闭窗口")
    let zoomButton = PanelHeader.iconButton("arrow.up.left.and.arrow.down.right", "放大")
    let menuButton = PanelHeader.iconButton("ellipsis", "窗口菜单")
    let actionButton = NSButton()
    let segments = NSSegmentedControl()
    let viewsButton = PanelHeader.chip("chevron.down")
    let branchButton = PanelHeader.chip("arrow.triangle.branch")
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let pinIcon = NSImageView(image: NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "已固定")!)
    private let statusIcon = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private var status: PanelStatus?
    private var views: PanelViews?
    private var pressed: NSPoint?

    init() {
        super.init(frame: .zero)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.textColor = .secondaryLabelColor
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
        for (control, action) in [(segments, #selector(selectSegment)), (viewsButton, #selector(popViews)), (branchButton, #selector(popBranches)),
                                  (menuButton, #selector(popMenu)), (zoomButton, #selector(zoom)), (actionButton, #selector(performStatusAction))] as [(NSControl, Selector)] {
            control.target = self
            control.action = action
        }
        [icon, titleLabel, segments, viewsButton, pinIcon, branchButton, statusIcon, statusLabel, actionButton, menuButton, zoomButton, closeButton].forEach(addSubview)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private static func iconButton(_ symbol: String, _ label: String) -> NSButton {
        let button = NSButton()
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

    func update(_ content: any PanelContent) {
        status = content.status
        views = content.views
        icon.image = NSImage(systemSymbolName: content.symbol, accessibilityDescription: nil)
        titleLabel.stringValue = content.title
        titleLabel.toolTip = content.title
        statusLabel.stringValue = status?.text ?? ""
        statusLabel.toolTip = status?.text
        statusIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: status?.text)
        statusIcon.toolTip = status?.text
        statusIcon.contentTintColor = status?.level == .problem ? .systemRed : .systemOrange
        actionButton.title = status?.action?.title ?? ""
        if let views {
            if segments.segmentCount != views.available.count { segments.segmentCount = views.available.count }
            for (index, view) in views.available.enumerated() where segments.label(forSegment: index) != view.title {
                segments.setLabel(view.title, forSegment: index)
            }
            segments.selectedSegment = views.available.firstIndex(of: views.current) ?? -1
            viewsButton.title = views.current.title
            viewsButton.setAccessibilityLabel("切换视图，当前为\(views.current.title)")
            branchButton.title = views.branch ?? ""
            branchButton.toolTip = views.branch.map { "分支：\($0)" }
            pinIcon.toolTip = "已固定为\(views.current.title)"
        }
        setAccessibilityLabel([content.title, status?.text].compactMap { $0 }.joined(separator: "，"))
        arrange()
    }

    func update(isFocused: Bool, isZoomed: Bool) {
        titleLabel.textColor = isFocused ? .labelColor : .secondaryLabelColor
        let label = isZoomed ? "还原" : "放大"
        guard zoomButton.toolTip != label else { return }
        zoomButton.image = NSImage(systemSymbolName: isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", accessibilityDescription: label)
        zoomButton.toolTip = label
        zoomButton.setAccessibilityLabel(label)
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
        func trailing(_ view: NSView, _ isShown: Bool) {
            view.isHidden = !isShown
            guard isShown else { return }
            right -= 22
            place(view, x: right, width: 22, height: 22)
        }
        trailing(closeButton, true)
        trailing(zoomButton, fit.buttons)
        trailing(menuButton, fit.buttons)

        var items: [(view: NSView, width: CGFloat, height: CGFloat)] = []
        func middle(_ view: NSView, _ isShown: Bool, width: CGFloat? = nil, height: CGFloat = 20) {
            view.isHidden = !isShown
            if isShown { items.append((view, width ?? ceil(view.fittingSize.width), height)) }
        }
        middle(pinIcon, isPinned, width: 12, height: 14)
        middle(segments, canSwitch && !isPinned && fit.segments)
        middle(viewsButton, canSwitch && !isPinned && !fit.segments)
        middle(branchButton, views?.branch != nil && fit.branch, width: min(150, ceil(branchButton.fittingSize.width)))
        middle(statusIcon, needsIcon, width: 14, height: 14)
        middle(actionButton, status?.action != nil)
        let statusWidth = ceil(statusLabel.fittingSize.width)
        middle(statusLabel, status != nil && fit.statusText, width: statusWidth, height: 14)

        let gap: CGFloat = 6, start: CGFloat = 10 + 16 + gap, available = right - gap - start
        let titleWidth = ceil(titleLabel.fittingSize.width), least = min(titleWidth, 36)
        func used() -> CGFloat { items.reduce(0) { $0 + $1.width + gap } }
        if let index = items.firstIndex(where: { $0.view === statusLabel }), used() + least > available {
            items[index].width = max(0, items[index].width - (used() + least - available))
            if items[index].width < 24 { statusLabel.isHidden = true; items.remove(at: index) }
        }
        while used() + least > available, let last = items.popLast() { last.view.isHidden = true }
        place(icon, x: 10, width: 16, height: 16)
        let title = max(0, min(titleWidth, available - used()))
        place(titleLabel, x: start, width: title, height: 16)
        var x = start + title + gap
        // 状态文字与其操作相邻，操作排在后面。
        if let action = items.firstIndex(where: { $0.view === actionButton }), let text = items.firstIndex(where: { $0.view === statusLabel }) { items.swapAt(action, text) }
        for item in items {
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
    @objc private func zoom() { onZoom?() }
    @objc private func performStatusAction() { status?.action?.perform() }

    private func pop(_ menu: NSMenu, from view: NSView) { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view) }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }

    // MARK: 拖动

    override func mouseDown(with event: NSEvent) {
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
