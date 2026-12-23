import AppKit
import WorkspaceCore

extension NSPasteboard.PasteboardType {
    static let workspacePanel = NSPasteboard.PasteboardType("app.workspace.panel")
}

/// 单个面板的外框：标题栏、状态、关闭按钮和拖放区域。
final class PanelView: NSView {
    let panelID: UUID
    let content: any PanelContent
    var onClose: (() -> Void)?
    var onDrop: ((_ panel: UUID, _ edge: Edge) -> Void)?
    var onZoom: (() -> Void)?

    private let header = PanelHeader()
    private let highlight = NSView()

    init(panelID: UUID, content: any PanelContent) {
        self.panelID = panelID
        self.content = content
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        header.panelID = panelID
        header.closeButton.target = self
        header.closeButton.action = #selector(closePanel)
        header.actionButton.target = self
        header.actionButton.action = #selector(performStatusAction)
        header.onDoubleClick = { [weak self] in self?.onZoom?() }
        highlight.wantsLayer = true
        highlight.isHidden = true
        [content.view, header, highlight].forEach(addSubview)
        registerForDraggedTypes([.workspacePanel])
        refresh()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: PanelHeader.height)
        content.view.frame = NSRect(x: 0, y: PanelHeader.height, width: bounds.width,
                                    height: max(0, bounds.height - PanelHeader.height))
    }

    func refresh() { header.update(title: content.title, status: content.status) }
    func setFocused(_ focused: Bool) { header.isFocused = focused }

    @objc private func closePanel() { onClose?() }
    @objc private func performStatusAction() { content.status?.action?.perform() }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { highlight.isHidden = true }
    override func draggingEnded(_ sender: any NSDraggingInfo) { highlight.isHidden = true }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        highlight.isHidden = true
        guard let id = draggedPanel(sender) else { return false }
        onDrop?(id, Self.edge(at: convert(sender.draggingLocation, from: nil), in: bounds))
        return true
    }

    private func draggedPanel(_ sender: any NSDraggingInfo) -> UUID? {
        // 只接受本应用发起的拖动。
        guard sender.draggingSource is PanelHeader,
              let id = sender.draggingPasteboard.string(forType: .workspacePanel).flatMap(UUID.init(uuidString:)),
              id != panelID else { return nil }
        return id
    }

    private func updateDrop(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard draggedPanel(sender) != nil else { return [] }
        var frame = bounds
        switch Self.edge(at: convert(sender.draggingLocation, from: nil), in: bounds) {
        case .left: frame.size.width /= 2
        case .right: frame.origin.x = frame.midX; frame.size.width /= 2
        case .top: frame.size.height /= 2
        case .bottom: frame.origin.y = frame.midY; frame.size.height /= 2
        }
        highlight.frame = frame
        highlight.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor
        highlight.isHidden = false
        return .move
    }

    /// 坐标原点在左上角，取相对距离最近的一边。
    static func edge(at point: CGPoint, in bounds: CGRect) -> Edge {
        guard bounds.width > 0, bounds.height > 0 else { return .right }
        let x = point.x / bounds.width, y = point.y / bounds.height
        let distances: [(Edge, CGFloat)] = [(.left, x), (.right, 1 - x), (.top, y), (.bottom, 1 - y)]
        return distances.min { $0.1 < $1.1 }!.0
    }
}

/// 面板标题栏，也是拖动手柄。
final class PanelHeader: NSView, NSDraggingSource {
    static let height: CGFloat = 28

    var panelID = UUID()
    var onDoubleClick: (() -> Void)?
    var isFocused = false { didSet { if isFocused != oldValue { updateColors() } } }
    let closeButton = NSButton()
    let actionButton = NSButton()
    private let titleLabel = NSTextField(labelWithString: "")
    private let statusIcon = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let line = NSBox()

    init() {
        super.init(frame: .zero)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
        actionButton.bezelStyle = .accessoryBarAction
        actionButton.controlSize = .small
        actionButton.font = .systemFont(ofSize: 11)
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭面板")
        closeButton.isBordered = false
        closeButton.toolTip = "关闭面板"
        let stack = NSStackView(views: [titleLabel, statusIcon, statusLabel, actionButton, NSView(), closeButton])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        line.boxType = .custom
        line.borderWidth = 0
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        addSubview(line)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor), line.heightAnchor.constraint(equalToConstant: 2),
        ])
        updateColors()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func update(title: String, status: PanelStatus?) {
        titleLabel.stringValue = title
        titleLabel.toolTip = title
        statusLabel.stringValue = status?.text ?? ""
        statusLabel.isHidden = status == nil
        statusIcon.isHidden = status.map { $0.level == .normal } ?? true
        statusIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        statusIcon.contentTintColor = status?.level == .problem ? .systemRed : .systemOrange
        actionButton.title = status?.action?.title ?? ""
        actionButton.isHidden = status?.action == nil
        setAccessibilityLabel([title, status?.text].compactMap { $0 }.joined(separator: "，"))
    }

    private func updateColors() {
        line.fillColor = isFocused ? .controlAccentColor : .clear
        titleLabel.textColor = isFocused ? .labelColor : .secondaryLabelColor
        statusLabel.textColor = .secondaryLabelColor
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() } else if let panel = superview as? PanelView {
            window?.makeFirstResponder(panel.content.focusView)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let item = NSPasteboardItem()
        item.setString(panelID.uuidString, forType: .workspacePanel)
        let dragged = NSDraggingItem(pasteboardWriter: item)
        dragged.setDraggingFrame(bounds, contents: snapshot())
        beginDraggingSession(with: [dragged], event: event, source: self)
    }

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
}
