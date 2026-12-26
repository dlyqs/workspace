import AppKit
import ProjectKit
import WorkspaceCore

/// 给只读内容一个明确的键盘落点。点击内部控件后仍由控件自身响应。
final class ProjectRegionRoot: NSView {
    init(_ child: NSView) {
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        child.autoresizingMask = [.width, .height]
        child.frame = bounds
        addSubview(child)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    var moveInReview: ((Int) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if window?.firstResponder === self, event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty,
           event.keyCode == 125 || event.keyCode == 126, moveInReview?(event.keyCode == 125 ? 1 : -1) == true { return }
        super.keyDown(with: event)
    }

    @objc func performFindPanelAction(_ sender: Any?) {
        func text(in root: NSView) -> NSTextView? {
            guard !root.isHidden else { return nil }
            if let view = root as? NSTextView, !view.isEditable, view.isSelectable { return view }
            for child in root.subviews {
                if let found = text(in: child) { return found }
            }
            return nil
        }
        guard let target = text(in: self) else { return }
        window?.makeFirstResponder(target)
        target.performFindPanelAction(sender)
    }
}

private final class RegionOutline: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshContrast),
                                                         name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    @objc private func refreshContrast() { needsDisplay = true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let strong = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let width: CGFloat = strong ? 3 : 2
        (strong ? NSColor.labelColor : .controlAccentColor).setStroke()
        let path = NSBezierPath(rect: bounds.insetBy(dx: width / 2, dy: width / 2))
        path.lineWidth = width
        path.stroke()
    }
}

final class TerminalDivider: NSView {
    var resize: ((CGFloat) -> Void)?
    var collapse: (() -> Void)?
    let button = NSButton()
    private let title = NSTextField(labelWithString: "终端")

    init() {
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.textColor = .secondaryLabelColor
        button.isBordered = false
        button.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "收起终端")
        button.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = "收起终端（⌥⌘1 恢复）"
        button.setAccessibilityLabel("收起终端")
        button.refusesFirstResponder = true
        button.target = self
        button.action = #selector(hideTerminal)
        addSubview(title)
        addSubview(button)
        setAccessibilityRole(.group)
        setAccessibilityLabel("拖动调整终端高度")
        toolTip = "拖动调整终端高度"
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    @objc private func hideTerminal() { collapse?() }

    override func layout() {
        super.layout()
        title.frame = NSRect(x: 10, y: 2, width: 32, height: 16)
        button.frame = NSRect(x: bounds.width - 32, y: 0, width: 30, height: bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - 16, y: bounds.midY - 1.5, width: 32, height: 3), xRadius: 2, yRadius: 2).fill()
    }

    override func resetCursorRects() {
        addCursorRect(NSRect(x: 0, y: 0, width: max(0, bounds.width - 32), height: bounds.height), cursor: .resizeUpDown)
    }

    private var offset: CGFloat?
    override func mouseDown(with event: NSEvent) {
        offset = superview.map { $0.convert(event.locationInWindow, from: nil).y - frame.minY }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let offset, let superview else { return }
        resize?(superview.convert(event.locationInWindow, from: nil).y - offset)
    }
    override func mouseUp(with event: NSEvent) { offset = nil }
}

final class ComparisonDivider: NSView {
    var resize: ((CGFloat) -> Void)?
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height).fill()
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - 1.5, y: bounds.midY - 16, width: 3, height: 32), xRadius: 2, yRadius: 2).fill()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    private var offset: CGFloat?
    override func mouseDown(with event: NSEvent) {
        offset = superview.map { $0.convert(event.locationInWindow, from: nil).x - frame.minX }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let offset, let superview else { return }
        resize?(superview.convert(event.locationInWindow, from: nil).x - offset)
    }
    override func mouseUp(with event: NSEvent) { offset = nil }
}

/// 有限的项目组合。外层工作台始终只持有一个面板，隐藏的区域保留原尺寸。
final class ProjectRegions: NSView {
    private let model: ProjectWindowModel
    private let outline = RegionOutline()
    let divider = TerminalDivider()
    let comparison = ComparisonDivider()
    var onSizeClassChanged: (() -> Void)?
    private var narrow: Bool?
    private var short: Bool?
    private let gap: CGFloat = 6
    private(set) var regions: [ProjectView: NSView] = [:]
    private(set) var visible: Set<ProjectView> = []
    private(set) var focused: ProjectView?
    private(set) var updating = false
    override var isFlipped: Bool { true }

    init(model: ProjectWindowModel) {
        self.model = model
        super.init(frame: .zero)
        addSubview(comparison)
        comparison.isHidden = true
        comparison.toolTip = "拖动调整文件和 Git 宽度"
        comparison.resize = { [weak self] x in
            guard let self, bounds.width > gap else { return }
            model.resizeFiles(x / (bounds.width - gap))
        }
        addSubview(divider)
        addSubview(outline)
        outline.isHidden = true
        divider.isHidden = true
        divider.resize = { [weak self] y in
            guard let self, bounds.height > divider.frame.height else { return }
            model.resizeTerminal(1 - y / (bounds.height - divider.frame.height))
        }
        divider.collapse = { model.collapseTerminal() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func region(of view: NSView) -> ProjectView? {
        visible.first { id in regions[id].map { view.isDescendant(of: $0) } == true }
    }

    /// 每个阈值留 24 pt 回差。初次排版直接按实际尺寸判定，拖动不改写用户布局。
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        guard size.width > 0, size.height > 0 else { return }
        let nextNarrow = size.width < (narrow == true ? 1004 : 980)
        let nextShort = size.height < (short == true ? 504 : 480)
        guard nextNarrow != narrow || nextShort != short else { return }
        narrow = nextNarrow
        short = nextShort
        if focused != nil, desiredRegions != visible { onSizeClassChanged?() }
    }

    private var desiredRegions: Set<ProjectView> {
        let mode = model.effectiveArrangement
        guard mode != .single else { return [model.view] }
        let bottom = mode.hasTerminal && !model.terminalCollapsed
        if bottom, short == true { return [model.view] }
        var desired: Set<ProjectView> = [model.content]
        if mode.comparesFiles, narrow != true, model.availableViews.contains(.git) {
            desired = [.files, .git]
        }
        if bottom { desired.insert(.terminal) }
        return desired
    }

    func show(make: (ProjectView) -> NSView) {
        updating = true
        defer { updating = false }
        let current = model.view
        let desired = desiredRegions
        focused = current
        visible = desired
        for id in ProjectView.allCases {
            if desired.contains(id), regions[id] == nil {
                let view = make(id)
                regions[id] = view
                addSubview(view, positioned: .below, relativeTo: comparison)
            }
            guard let view = regions[id] else { continue }
            view.isHidden = !desired.contains(id)
            view.setAccessibilityLabel(id.title + (current == id ? "，当前输入区域" : ""))
        }
        divider.isHidden = !desired.contains(.terminal) || desired.count < 2
        let sideBySide = desired.isSuperset(of: [.files, .git])
        if model.isSideBySide != sideBySide { model.isSideBySide = sideBySide }
        comparison.isHidden = !sideBySide
        outline.isHidden = desired.count < 2
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0, let focused else { return }
        if visible.count == 1 {
            regions[focused]?.frame = bounds
            return
        }
        var top = bounds
        if !divider.isHidden {
            let bar = min(20, bounds.height / 4)
            let height = bounds.height - bar
            top.size.height = (height * (1 - model.terminalFraction)).rounded()
            divider.frame = NSRect(x: 0, y: top.height, width: bounds.width, height: bar)
            regions[.terminal]?.frame = NSRect(x: 0, y: top.height + bar, width: bounds.width, height: height - top.height)
        }
        if !comparison.isHidden {
            let left = ((bounds.width - gap) * model.fileFraction).rounded()
            regions[.files]?.frame = NSRect(x: 0, y: 0, width: left, height: top.height)
            comparison.frame = NSRect(x: left, y: 0, width: gap, height: top.height)
            regions[.git]?.frame = NSRect(x: left + gap, y: 0, width: bounds.width - left - gap, height: top.height)
        } else {
            regions[model.content]?.frame = top
        }
        outline.frame = regions[focused]?.frame ?? .zero
    }
}
