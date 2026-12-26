import AppKit
import WorkspaceCore

/// 标签栏的底色，铺在透明的标题栏下面。
final class TabStripBackdrop: NSView {
    private static let color = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.055, alpha: 1) : NSColor(srgbRed: 0.905, green: 0.91, blue: 0.922, alpha: 1)
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Self.color.cgColor }
}

/// 标题栏中的标签栏。当前标签与下方内容相连，末尾依次是新建标签页和新面板。空白处可拖动 macOS 窗口。
final class TabBar: NSView {
    struct Item: Equatable {
        var id: UUID
        var title: String
        var symbol = "macwindow"
        var isActive: Bool
        /// 后台有程序结束或连接断开。
        var isMarked: Bool
        var isNamed = false
    }

    /// 与紧凑标题栏同高，当前标签才能贴住下边缘。
    static let height: CGFloat = 40
    /// 标签上方留白，以及文字和按钮的中线。中线与窗口左上角的按钮对齐。
    fileprivate static let top: CGFloat = 5, middle: CGFloat = 21
    private static let widest: CGFloat = 200, narrowest: CGFloat = 56, spacing: CGFloat = 2
    /// 始终留出一段空白用于拖动 macOS 窗口。
    private static let grip: CGFloat = 28
    /// 拖动面板时，在标签上停留多久后切换。
    static let hoverDelay: Duration = .milliseconds(500)

    private unowned let workbench: WorkbenchController
    private let windowID: UUID
    private(set) var items: [Item] = []
    private var views: [UUID: TabItemView] = [:]
    private let strip = TabStrip(), shape = ActiveTabShape(), divider = NSView()
    let addButton = HoverButton(label: "新建标签页", toolTip: "新建标签页（⌘T）")
    let panelButton = HoverButton(label: "新面板", toolTip: "新建面板（⌥⌘N）")
    let allButton = HoverButton(label: "全部标签", toolTip: "搜索全部标签和后台提醒")
    private var lastWidth: CGFloat = 0
    private var offset: CGFloat = 0
    private var hovered: (tab: UUID, since: ContinuousClock.Instant)?
    /// 正在拖动的标签及其左边缘。
    private var dragged: (id: UUID, x: CGFloat, index: Int)?
    /// 连续点按关闭时保持标签宽度，下一个关闭按钮正好在指针下。指针离开后恢复。
    private var heldWidth: CGFloat?
    private var isPointerInside = false
    /// 各视图的目标位置。动画进行中再次排版时不打断。
    private var targets: [ObjectIdentifier: NSRect] = [:]

    init(window: UUID, workbench: WorkbenchController) {
        windowID = window
        self.workbench = workbench
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: Self.height))
        strip.clipsToBounds = true
        strip.addSubview(shape)
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        addButton.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        addButton.target = self
        addButton.action = #selector(addTab)
        allButton.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        allButton.font = .systemFont(ofSize: 12)
        allButton.target = self
        allButton.action = #selector(showAll)
        panelButton.image = Self.panelImage
        panelButton.font = .systemFont(ofSize: 12)
        panelButton.target = self
        panelButton.action = #selector(addPanel)
        divider.wantsLayer = true
        [strip, allButton, addButton, divider, panelButton].forEach(addSubview)
        registerForDraggedTypes([.workspacePanel])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("标签页")
        // 只给出范围，由工具栏分配剩余宽度。指定偏好宽度会让整个标签栏被收进溢出菜单。
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 90), widthAnchor.constraint(lessThanOrEqualToConstant: 4000),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// 分成两栏的窗口，右栏带加号，与新建标签页的单个加号区分。
    private static let panelImage: NSImage = {
        let image = NSImage(size: NSSize(width: 19, height: 14), flipped: false) { _ in
            NSColor.black.set()
            let frame = NSBezierPath(roundedRect: NSRect(x: 0.75, y: 0.75, width: 17.5, height: 12.5), xRadius: 3, yRadius: 3)
            frame.move(to: NSPoint(x: 7.5, y: 1)); frame.line(to: NSPoint(x: 7.5, y: 13))
            frame.lineWidth = 1.3
            frame.stroke()
            let plus = NSBezierPath()
            plus.move(to: NSPoint(x: 10.2, y: 7)); plus.line(to: NSPoint(x: 15.6, y: 7))
            plus.move(to: NSPoint(x: 12.9, y: 4.3)); plus.line(to: NSPoint(x: 12.9, y: 9.7))
            plus.lineWidth = 1.3
            plus.lineCapStyle = .round
            plus.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()

    override var isFlipped: Bool { true }

    func showPlacement(_ destination: String) {
        let label = "新建面板（\(destination)）"
        panelButton.toolTip = label + "　⌥⌘N"
        panelButton.setAccessibilityLabel(label)
    }

    func show(_ items: [Item], canAddPanel: Bool) {
        panelButton.isEnabled = canAddPanel
        if !canAddPanel {
            panelButton.toolTip = "请直接在空标签页中选择内容"
            panelButton.setAccessibilityLabel("新建面板")
        }
        guard items != self.items else { return }
        let activeChanged = items.first(where: \.isActive)?.id != self.items.first(where: \.isActive)?.id || items.count != self.items.count
        let isClosing = items.count < self.items.count, isReordering = items.map(\.id) != self.items.map(\.id) && items.count == self.items.count
        if isClosing, isPointerInside { heldWidth = heldWidth ?? itemWidth } else if items.count > self.items.count { heldWidth = nil }
        if items.map(\.id) != self.items.map(\.id) { cancelDrag() }
        self.items = items
        let ids = Set(items.map(\.id))
        for (id, view) in views where !ids.contains(id) {
            targets[ObjectIdentifier(view)] = nil
            view.removeFromSuperview()
            views[id] = nil
        }
        for item in items {
            let view = views[item.id] ?? make(item.id)
            view.show(item)
        }
        updateStacking()
        let active = items.first(where: \.isActive)
        shape.isHidden = active == nil
        arrange(revealsActive: activeChanged, animates: isClosing || isReordering)
        updateSeparators()
    }

    private func updateStacking() {
        let active = items.first(where: \.isActive).flatMap { views[$0.id] }
        let moving = dragged.flatMap { views[$0.id] }
        var order: [NSView] = items.compactMap { views[$0.id] }.filter { $0 !== active && $0 !== moving }
        order.append(shape)
        if let active, active !== moving { order.append(active) }
        if let moving { order.append(moving) }
        if strip.subviews != order { strip.subviews = order }
    }

    private func make(_ id: UUID) -> TabItemView {
        let view = TabItemView(id: id)
        view.onSelect = { [weak self] in self?.workbench.activateTab(id) }
        view.onClose = { [weak self] in self?.workbench.requestCloseTab(id) }
        view.onRename = { [weak self] in self?.workbench.renameTab(id, to: $0) }
        view.onHover = { [weak self] in self?.updateSeparators() }
        view.onDrag = { [weak self] in self?.drag(id, pointer: $0, grab: $1) }
        view.onDrop = { [weak self] in self?.drop(at: $0) }
        views[id] = view
        strip.addSubview(view)
        return view
    }

    override func layout() {
        super.layout()
        arrange(revealsActive: lastWidth != bounds.width)
        lastWidth = bounds.width
    }

    // MARK: 排列

    private var showsPanelTitle: Bool { bounds.width >= 420 }
    private var panelWidth: CGFloat { showsPanelTitle ? 76 : 32 }
    private var available: CGFloat { max(0, bounds.width - 39 - panelWidth - (bounds.width >= 300 ? Self.grip : 0)) }
    private var allWidth: CGFloat {
        guard items.count > 1, available < CGFloat(items.count) * 96 + 16 else { return 0 }
        return bounds.width >= 420 ? 85 : 30
    }
    private var room: CGFloat { max(0, available - allWidth) }

    // 开始收窄时先让出后台标签的空间。布局、滚动和拖动使用同一组边界。
    private var itemWidth: CGFloat {
        let span = room - ActiveTabShape.flare * 2 - Self.spacing * CGFloat(max(0, items.count - 1))
        let count = CGFloat(max(1, items.count))
        let regular = span / count
        let width = regular < 144 && count > 1 ? (span - 144) / (count - 1) : regular
        let natural = max(Self.narrowest, min(Self.widest, width.rounded(.down)))
        return heldWidth.map { min($0, natural) } ?? natural
    }

    private func positions(for order: [Item]) -> [CGRect] {
        let width = itemWidth, flare = ActiveTabShape.flare
        var x = flare
        return order.map { item in
            let w = item.isActive ? max(width, min(144, room - 2 * flare)) : width
            defer { x += w + Self.spacing }
            return CGRect(x: x, y: Self.top, width: w, height: bounds.height - Self.top)
        }
    }

    static func shouldAnimate(requested: Bool, visible: Bool, reduceMotion: Bool) -> Bool {
        requested && visible && !reduceMotion
    }

    private func arrange(revealsActive: Bool, animates: Bool = false) {
        var order = items
        if let dragged, let from = order.firstIndex(where: { $0.id == dragged.id }) {
            let item = order.remove(at: from)
            order.insert(item, at: dragged.index)
        }
        let flare = ActiveTabShape.flare, frames = positions(for: order), room = room
        let total = (frames.last?.maxX ?? 0) + flare
        if revealsActive, let active = items.firstIndex(where: \.isActive) {
            let frame = frames[active]
            offset = min(frame.minX - flare, max(offset, frame.maxX + flare - room))
        }
        allButton.isHidden = allWidth == 0
        allButton.title = showsPanelTitle ? "全部标签 " : ""
        allButton.imagePosition = showsPanelTitle ? .imageTrailing : .imageOnly
        let buttons = allButton.isHidden ? [addButton, panelButton] : [allButton, addButton, panelButton]
        setAccessibilityChildren(items.compactMap { views[$0.id] } + buttons)
        offset = max(0, min(offset, total - room))
        let animates = Self.shouldAnimate(requested: animates, visible: window?.isVisible == true,
                                           reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let end = min(total, room)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animates ? 0.16 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            place(strip, NSRect(x: 0, y: 0, width: end, height: bounds.height), animates: animates)
            for (index, item) in order.enumerated() {
                guard let view = views[item.id] else { continue }
                var frame = frames[index].offsetBy(dx: -offset, dy: 0)
                let isDragged = dragged?.id == item.id
                if isDragged, let x = dragged?.x { frame.origin.x = max(flare - offset, min(x, total - flare - frame.width - offset)) }
                // 新标签直接出现在自己的位置，拖动中的标签紧跟指针。
                let moves = animates && !isDragged && targets[ObjectIdentifier(view)] != nil
                place(view, frame, animates: moves)
                if item.isActive { place(shape, frame.insetBy(dx: -flare, dy: 0), animates: moves) }
            }
            place(allButton, NSRect(x: end, y: Self.middle - 13, width: allWidth, height: 26), animates: animates)
            let controls = end + allWidth
            place(addButton, NSRect(x: controls, y: Self.middle - 13, width: 28, height: 26), animates: animates)
            place(divider, NSRect(x: controls + 33, y: Self.middle - 8, width: 1, height: 16), animates: animates)
            panelButton.title = showsPanelTitle ? " 新面板" : ""
            panelButton.imagePosition = showsPanelTitle ? .imageLeading : .imageOnly
            place(panelButton, NSRect(x: controls + 39, y: Self.middle - 13, width: panelWidth, height: 26), animates: animates)
        }
    }

    private func place(_ view: NSView, _ frame: NSRect, animates: Bool) {
        let key = ObjectIdentifier(view)
        guard targets[key] != frame else { return }
        targets[key] = frame
        if animates { view.animator().frame = frame } else { view.frame = frame }
    }

    /// 当前或悬停的标签两侧不画分隔线。
    private func updateSeparators() {
        func isPlain(_ index: Int) -> Bool { !items[index].isActive && views[items[index].id]?.isHovered != true }
        for (index, item) in items.enumerated() {
            views[item.id]?.showsSeparator = isPlain(index) && (index + 1 == items.count || isPlain(index + 1))
        }
    }

    override func updateLayer() { divider.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor }
    override var wantsUpdateLayer: Bool { true }

    override func mouseEntered(with event: NSEvent) { isPointerInside = true }
    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        guard heldWidth != nil else { return }
        heldWidth = nil
        arrange(revealsActive: false, animates: true)
    }

    /// 标签过多时横向滚动。
    override func scrollWheel(with event: NSEvent) {
        offset -= abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        arrange(revealsActive: false)
    }

    @objc private func showAll() {
        workbench.showAllTabs(in: windowID)
    }
    @objc private func addTab() { workbench.newTab(in: windowID) }
    @objc private func addPanel() { workbench.newPanel(in: windowID) }

    // MARK: 拖动排序

    /// 拖动期间只移动视图。松开前不修改标签、持久布局或最近使用顺序。
    private func drag(_ id: UUID, pointer: CGPoint, grab: CGFloat) {
        guard let from = items.firstIndex(where: { $0.id == id }) else { return }
        let valid = strip.bounds.contains(pointer)
        let index = valid ? insertion(from: from, x: pointer.x) : from
        let x = valid ? pointer.x - grab : positions(for: items)[from].minX - offset
        let changed = dragged?.index != index
        dragged = (id, x, index)
        updateStacking()
        arrange(revealsActive: false, animates: changed)
    }

    private func drop(at point: CGPoint) {
        guard let drag = dragged, let from = items.firstIndex(where: { $0.id == drag.id }) else { return }
        dragged = nil
        updateStacking()
        if strip.bounds.contains(point) {
            let index = insertion(from: from, x: point.x)
            if index != from { workbench.moveTab(drag.id, to: index) }
        }
        arrange(revealsActive: false, animates: true)
    }

    @discardableResult
    func cancelDrag() -> Bool {
        guard let drag = dragged else { return false }
        views[drag.id]?.cancelDrag()
        dragged = nil
        updateStacking()
        arrange(revealsActive: false)
        return true
    }

    /// 比较原始位置，避免在动画中被让位的标签反复触发重排。
    private func insertion(from: Int, x: CGFloat) -> Int {
        let frames = positions(for: items), position = x + offset
        var index = from
        while index + 1 < frames.count && position > frames[index + 1].midX { index += 1 }
        while index > 0 && position < frames[index - 1].midX { index -= 1 }
        return index
    }

    func beginRenaming(_ id: UUID) { views[id]?.beginRenaming() }

    // MARK: 拖动面板经过标签

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if sender.workspacePanel != nil { hover(at: convert(sender.draggingLocation, from: nil), now: .now) }
        // 标签本身不接收面板，切换后再选择落点。
        return []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { hovered = nil; highlight() }
    override func draggingEnded(_ sender: any NSDraggingInfo) { hovered = nil; highlight() }

    func hover(at point: CGPoint, now: ContinuousClock.Instant) {
        guard strip.frame.contains(point) else { hovered = nil; return highlight() }
        let tab = items.first { item in views[item.id].map { $0.convert($0.bounds, to: self).contains(point) } ?? false }
        guard let tab, !tab.isActive else { hovered = nil; return highlight() }
        if hovered?.tab != tab.id { hovered = (tab.id, now); return highlight() }
        guard let hovered, now - hovered.since >= Self.hoverDelay else { return }
        self.hovered = nil
        highlight()
        workbench.activateTab(tab.id)
    }

    private func highlight() { for (id, view) in views { view.isTargeted = id == hovered?.tab } }
}

/// 标签的滚动范围，超出部分裁掉。
private final class TabStrip: NSView {
    override var isFlipped: Bool { true }
}

/// 当前标签的底：上方圆角，下方向两侧外扩，与内容区连成一片。
private final class ActiveTabShape: NSView {
    static let flare: CGFloat = 8

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let flare = Self.flare, radius: CGFloat = 9, left = flare, right = bounds.width - flare, bottom = bounds.height
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 0, y: bottom))
        path.appendArc(from: NSPoint(x: left, y: bottom), to: NSPoint(x: left, y: bottom - flare), radius: flare)
        path.appendArc(from: NSPoint(x: left, y: 0), to: NSPoint(x: left + radius, y: 0), radius: radius)
        path.appendArc(from: NSPoint(x: right, y: 0), to: NSPoint(x: right, y: radius), radius: radius)
        path.appendArc(from: NSPoint(x: right, y: bottom), to: NSPoint(x: bounds.width, y: bottom), radius: flare)
        path.close()
        NSColor.windowBackgroundColor.setFill()
        path.fill()
    }
}

/// 无边框按钮，指针经过时显示圆角底色。
final class HoverButton: NSButton {
    private var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }

    init(label: String, toolTip: String) {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        imagePosition = .imageOnly
        imageHugsTitle = true
        refusesFirstResponder = true
        contentTintColor = .secondaryLabelColor
        self.toolTip = toolTip
        setAccessibilityLabel(label)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    /// 隐藏后收不到指针离开的通知。
    override func viewDidHide() { super.viewDidHide(); isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled, isHovered || isHighlighted {
            (isHighlighted ? NSColor.tertiaryLabelColor : .quaternaryLabelColor).setFill()
            let radius = min(8, bounds.height / 2)
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        super.draw(dirtyRect)
    }
}

private final class TabItemView: NSView, NSTextFieldDelegate {
    private let id: UUID
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    /// 参数为 nil 表示没有改动。
    var onRename: ((String?) -> Void)?
    var onHover: (() -> Void)?
    var onDrag: ((_ pointer: CGPoint, _ grab: CGFloat) -> Void)?
    var onDrop: ((CGPoint) -> Void)?
    var isTargeted = false { didSet { if isTargeted != oldValue { needsDisplay = true } } }
    var showsSeparator = false { didSet { if showsSeparator != oldValue { needsDisplay = true } } }
    private(set) var isHovered = false
    private var item: TabBar.Item?
    private var pressed: (x: CGFloat, grab: CGFloat)?
    private var isDragging = false
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let closeButton = HoverButton(label: "关闭标签页", toolTip: "关闭标签页（⇧⌘W）")
    private var editor: NSTextField?

    init(id: UUID) {
        self.id = id
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingMiddle
        icon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        closeButton.symbolConfiguration = .init(pointSize: 9, weight: .medium)
        closeButton.target = self
        closeButton.action = #selector(close)
        [icon, label, closeButton].forEach(addSubview)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilitySubrole(.tabButtonSubrole)
        // 标签是单个辅助功能元素，关闭和改名通过操作菜单提供。
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "关闭标签页") { [weak self] in self?.onClose?(); return true },
            NSAccessibilityCustomAction(name: "重命名") { [weak self] in self?.beginRenaming(); return true },
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func show(_ item: TabBar.Item) {
        guard item != self.item else { return }
        self.item = item
        label.stringValue = item.title
        label.textColor = .labelColor
        // 有提醒时，警告图标取代内容图标。
        icon.image = NSImage(systemSymbolName: item.isMarked ? "exclamationmark.triangle.fill" : item.symbol, accessibilityDescription: nil)
        icon.contentTintColor = item.isMarked || item.isActive ? .labelColor : .secondaryLabelColor
        toolTip = item.isMarked ? "\(item.title)：有程序结束或连接断开" : item.title
        setAccessibilityLabel(item.isMarked ? "\(item.title)，有程序结束或连接断开" : item.title)
        setAccessibilityValue(item.isActive)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let middle = TabBar.middle - TabBar.top
        // 窄标签只在当前页保留关闭按钮。
        closeButton.isHidden = bounds.width < 90 && item?.isActive != true
        closeButton.frame = NSRect(x: bounds.width - 25, y: middle - 9, width: 18, height: 18)
        icon.frame = NSRect(x: 9, y: middle - 8, width: 16, height: 16)
        let end = closeButton.isHidden ? bounds.width - 6 : bounds.width - 28
        // 紧凑标签优先保留手动名称，后台提醒仍有独立图标。
        icon.isHidden = item?.isNamed == true && item?.isMarked == false && end - 30 < 42
        let start: CGFloat = icon.isHidden ? 6 : 30
        label.frame = NSRect(x: start, y: middle - 8, width: max(0, end - start), height: 16)
        label.isHidden = end - start < 26
        label.alignment = icon.isHidden ? .center : .left
        if label.isHidden, closeButton.isHidden { icon.frame.origin.x = ((bounds.width - 16) / 2).rounded() }
        editor?.frame = NSRect(x: 5, y: middle - 10, width: max(0, bounds.width - 10), height: 20)
    }

    override func draw(_ dirtyRect: NSRect) {
        let middle = TabBar.middle - TabBar.top
        if isTargeted || (isHovered && item?.isActive != true) {
            (isTargeted ? NSColor.controlAccentColor.withAlphaComponent(0.25) : .quaternaryLabelColor).setFill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: middle - 13, width: bounds.width, height: 26), xRadius: 8, yRadius: 8).fill()
        } else if showsSeparator {
            NSColor.tertiaryLabelColor.setFill()
            NSRect(x: bounds.width - 1, y: middle - 8, width: 1, height: 16).fill()
        }
    }

    // MARK: 鼠标

    override func hitTest(_ point: NSPoint) -> NSView? {
        // 文字与图标不单独接收点按。
        let hit = super.hitTest(point)
        return hit === label || hit === icon ? self : hit
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    private func setHovered(_ value: Bool) {
        isHovered = value
        needsDisplay = true
        onHover?()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { return beginRenaming() }
        pressed = (event.locationInWindow.x, convert(event.locationInWindow, from: nil).x)
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed, let superview else { return }
        if !isDragging, abs(event.locationInWindow.x - pressed.x) < 5 { return }
        isDragging = true
        onDrag?(superview.convert(event.locationInWindow, from: nil), pressed.grab)
    }

    override func mouseUp(with event: NSEvent) {
        guard pressed != nil, let superview else { return }
        defer { cancelDrag() }
        if isDragging {
            onDrop?(superview.convert(event.locationInWindow, from: nil))
        } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onSelect?()
        }
    }

    func cancelDrag() {
        pressed = nil
        isDragging = false
    }

    /// 按下滚轮关闭标签页。
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2, bounds.contains(convert(event.locationInWindow, from: nil)) { onClose?() } else { super.otherMouseUp(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(ActionItem("重命名") { [weak self] in self?.beginRenaming() })
        menu.addItem(.separator())
        menu.addItem(ActionItem("关闭标签页") { [weak self] in self?.onClose?() })
        return menu
    }

    override func accessibilityPerformPress() -> Bool { onSelect?(); return true }

    @objc private func close() { onClose?() }

    // MARK: 改名

    func beginRenaming() {
        guard editor == nil, let item else { return }
        let field = NSTextField(string: item.title)
        field.font = label.font
        field.controlSize = .small
        field.placeholderString = "留空使用默认名称"
        field.delegate = self
        field.setAccessibilityLabel("标签页名称")
        editor = field
        addSubview(field)
        needsLayout = true
        // 成为第一响应者时已全选。再次选择文字会先结束本次编辑。
        window?.makeFirstResponder(field)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(cancelOperation(_:)) else { return false }
        finish(nil)
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) { finish(editor?.stringValue) }

    private func finish(_ name: String?) {
        guard let field = editor else { return }
        editor = nil
        let current = item?.title
        // 仍在结束编辑的过程中，下一轮再移除输入框并归还焦点。
        DispatchQueue.main.async { [weak self] in
            field.removeFromSuperview()
            guard let self else { return }
            // 未改动时不把默认名称固定下来。
            onRename?(name == current ? nil : name)
        }
    }
}
