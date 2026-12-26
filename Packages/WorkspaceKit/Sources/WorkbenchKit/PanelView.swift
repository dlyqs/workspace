import AppKit
import WorkspaceCore

/// 单个面板的外框：标题栏、内容和边框。
final class PanelView: NSView {
    let panelID: UUID
    private(set) var content: any PanelContent
    var onClose: (() -> Void)?
    // 单面板由窗口接管标题，首次分屏或改用横排时再装配局部控件。
    var configureHeader: ((PanelHeader) -> Void)?
    private var localHeader: PanelHeader?
    var header: PanelHeader {
        if let localHeader { return localHeader }
        let view = PanelHeader()
        localHeader = view
        view.panelID = panelID
        view.closeButton.target = self
        view.closeButton.action = #selector(closePanel)
        view.isHidden = integratedHeader
        configureHeader?(view)
        configureHeader = nil
        addSubview(view)
        view.update(content)
        return view
    }
    var integratedHeader = false {
        didSet {
            guard integratedHeader != oldValue else { return }
            localHeader?.isHidden = integratedHeader
            needsLayout = true
        }
    }
    private var isHighlighted = false { didSet { if isHighlighted != oldValue { needsDisplay = true } } }

    init(panelID: UUID, content: any PanelContent) {
        self.panelID = panelID
        self.content = content
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        wantsLayer = true
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshContrast),
                                                         name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        clipsToBounds = true
        addSubview(content.view)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// 换成另一种内容，原内容的会话由新内容接管。
    func replaceContent(_ content: any PanelContent) {
        if self.content.view.superview === self { self.content.view.removeFromSuperview() }
        self.content = content
        addSubview(content.view, positioned: .below, relativeTo: localHeader)
        needsLayout = true
        refresh()
    }

    override var isFlipped: Bool { true }
    /// 内容不接收键盘时由外框接收，避免按键仍送往之前的面板。
    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        if !integratedHeader { header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: PanelHeader.height) }
        let top: CGFloat = integratedHeader ? 1 : PanelHeader.height
        content.view.frame = NSRect(x: 1, y: top, width: max(0, bounds.width - 2), height: max(0, bounds.height - top - 1))
    }

    @objc private func refreshContrast() { needsDisplay = true }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        updateBorder(increasedContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }

    func updateBorder(increasedContrast strong: Bool) {
        guard let layer else { return }
        layer.cornerRadius = 8
        layer.backgroundColor = NSColor.controlBackgroundColor.cgColor
        // 通过线宽和明度同时标明输入目标，不改变面板布局。
        layer.borderWidth = isHighlighted ? (strong ? 3 : 2) : 1
        layer.borderColor = (isHighlighted ? (strong ? NSColor.labelColor : .controlAccentColor) : .separatorColor).cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func refresh() { localHeader?.update(content) }

    /// `isAlone` 表示同时只显示这一个窗口，无需标出焦点。
    func update(isFocused: Bool, isZoomed: Bool, isAlone: Bool, hiddenCount: Int = 0) {
        isHighlighted = isFocused && !isAlone
        localHeader?.update(isFocused: isFocused, isZoomed: isZoomed, hiddenCount: hiddenCount)
    }

    @objc private func closePanel() { onClose?() }
}
