import AppKit
import WorkspaceCore

/// 平铺一个标签页的面板。全部面板都是直接子视图，移动、放大和切换标签页只改变位置与可见性。
final class TileView: NSView {
    private unowned let workbench: WorkbenchController
    private var tab: TabLayout?
    private var panels: [UUID: PanelView] = [:]
    private var gutters: [Gutter] = []
    private var resizing: (gutter: Gutter, start: [Double], origin: CGPoint)?
    private let preview = DropPreview()
    /// 空标签页中显示的内容。
    let empty: NSView?
    private var drop: DropTarget?
    var previewFrame: CGRect? { preview.isHidden ? nil : preview.frame }
    var onPlacementChange: ((String) -> Void)?

    init(workbench: WorkbenchController, empty: NSView?) {
        self.workbench = workbench
        self.empty = empty
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        preview.isHidden = true
        if let empty { addSubview(empty) }
        addSubview(preview)
        registerForDraggedTypes([.workspacePanel])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// 与当前标签同色，两者才能连成一片。
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }

    private var area: CGRect { bounds.insetBy(dx: min(TileMetrics.gap, bounds.width / 2), dy: min(TileMetrics.gap, bounds.height / 2)) }
    /// 可用于平铺的尺寸。
    var areaSize: CGSize { window?.layoutIfNeeded(); return area.size }

    /// `views` 是本窗口全部标签页中已创建的面板。
    func show(_ tab: TabLayout, views: [UUID: PanelView]) {
        for (id, view) in panels where views[id] == nil && view.superview === self { view.removeFromSuperview() }
        for view in views.values where view.superview !== self { addSubview(view, positioned: .below, relativeTo: preview) }
        self.tab = tab
        panels = views
        place()
    }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        let result = tab?.visible?.measure(in: area, gap: TileMetrics.gap)
        let frames = Dictionary(uniqueKeysWithValues: (result?.panels ?? []).map { ($0.id, $0.frame) })
        gutters = result?.gutters ?? []
        for (id, view) in panels {
            // 隐藏的面板保持原尺寸，终端内的程序不会因切换标签页而重排。
            if let frame = frames[id], frame.width > 0, frame.height > 0 { view.frame = backingAlignedRect(frame, options: .alignAllEdgesNearest) }
            view.isHidden = frames[id] == nil
        }
        if let tab, tab.root != nil {
            onPlacementChange?(WorkbenchController.destination(for: tab, size: area.size, compact: true))
        }
        empty?.isHidden = tab?.root != nil
        empty?.frame = bounds
        window?.invalidateCursorRects(for: self)
    }

    // MARK: 间隙

    override func resetCursorRects() {
        for gutter in gutters { addCursorRect(gutter.frame, cursor: gutter.axis == .horizontal ? .resizeLeftRight : .resizeUpDown) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        beginResize(at: point, clicks: event.clickCount)
    }

    func beginResize(at point: CGPoint, clicks: Int) {
        guard let gutter = gutters.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }) else { return }
        if clicks == 2 { return workbench.equalize(split: gutter.split) }
        guard let start = tab?.root?.split(gutter.split)?.fractions else { return }
        resizing = (gutter, start, point)
    }

    override func mouseDragged(with event: NSEvent) { continueResize(to: convert(event.locationInWindow, from: nil)) }

    func continueResize(to point: CGPoint) {
        guard let resizing else { return }
        let delta = resizing.gutter.axis == .horizontal ? point.x - resizing.origin.x : point.y - resizing.origin.y
        workbench.resize(resizing.gutter, from: resizing.start, by: delta)
    }

    override func mouseUp(with event: NSEvent) { resizing = nil }

    // MARK: 拖放

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { clearDrop() }
    override func draggingEnded(_ sender: any NSDraggingInfo) { clearDrop() }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { clearDrop() }
        guard let panel = sender.workspacePanel, let drop,
              showDrop(of: panel, at: convert(sender.draggingLocation, from: nil)), self.drop == drop else { return false }
        return workbench.move(panel, to: drop)
    }

    private func updateDrop(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let panel = sender.workspacePanel else { clearDrop(); return [] }
        return showDrop(of: panel, at: convert(sender.draggingLocation, from: nil)) ? .move : []
    }

    /// 计算落点并显示预览。没有有效落点时返回 false。
    func showDrop(of panel: UUID, at point: CGPoint) -> Bool {
        let area = area
        let local = CGPoint(x: point.x - area.minX, y: point.y - area.minY)
        guard let tab, let found = tab.drop(panel, at: local, in: area.size) else { clearDrop(); return false }
        // 移走源面板后相邻分屏会重新分配空间，放大也会解除。用布局副本算出最终矩形。
        var candidate = workbench.layout
        guard candidate.move(panel, to: found.target),
              let tree = candidate.tab(tab.id)?.visible,
              let frame = tree.measure(in: area, gap: TileMetrics.gap).panels.first(where: { $0.id == panel })?.frame
        else { clearDrop(); return false }
        drop = found.target
        preview.show(found.target)
        preview.frame = backingAlignedRect(frame, options: .alignAllEdgesNearest)
        preview.isHidden = false
        return true
    }

    func clearDrop() {
        drop = nil
        preview.isHidden = true
    }
}

extension NSDraggingInfo {
    /// 只接受本应用发起的拖动。
    @MainActor var workspacePanel: UUID? {
        guard draggingSource is PanelHeader else { return nil }
        return draggingPasteboard.string(forType: .workspacePanel).flatMap(UUID.init(uuidString:))
    }
}

/// 落点预览。
private final class DropPreview: NSView {
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .controlAccentColor
        addSubview(label)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ target: DropTarget) {
        label.stringValue = switch target {
        case .swap: "互换位置"
        case let .outer(_, edge): edge.axis == .horizontal ? "占一整列" : "占一整行"
        case let .edge(_, edge):
            switch edge {
            case .left: "放在左边"
            case .right: "放在右边"
            case .top: "放在上边"
            case .bottom: "放在下边"
            }
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size = label.fittingSize
        label.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 8
        layer?.borderWidth = 2
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.2).cgColor
    }
}
