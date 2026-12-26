import AppKit
import WorkspaceCore

/// 只传值，工具栏和侧栏不持有会话。点击时重新按面板 ID 校验。
public struct ProjectBadge: Equatable {
    let label: String
    let symbol: String
    let detail: String
    public let actionable: Bool
    let warning: Bool

    public init(_ label: String, symbol: String, detail: String, actionable: Bool = false, warning: Bool = false) {
        self.label = label
        self.symbol = symbol
        self.detail = detail
        self.actionable = actionable
        self.warning = warning
    }
}

enum NavigationMetrics {
    static let sidebar: CGFloat = 212
    static let row: CGFloat = 38
    static let threshold: CGFloat = 1180
    static let hysteresis: CGFloat = 24
    static func width(_ value: CGFloat) -> CGFloat { min(340, max(184, value)) }
}

extension WorkbenchController {
    var sidebarWidth: CGFloat {
        get {
            let width = preferences.double(forKey: "window.sidebar.width")
            return width > 0 ? NavigationMetrics.width(width) : NavigationMetrics.sidebar
        }
        set { preferences.set(NavigationMetrics.width(newValue), forKey: "window.sidebar.width") }
    }

    var horizontalTabs: Bool { preferences.bool(forKey: "window.tabs.horizontal") }
    var sidebarCollapsed: Bool { preferences.bool(forKey: "window.sidebar.collapsed") }
    var startEnabled: Bool { !preferences.bool(forKey: "window.start.hidden") }

    @objc public func toggleHorizontalTabs(_ sender: Any?) {
        preferences.set(!horizontalTabs, forKey: "window.tabs.horizontal")
        updateNavigation()
    }

    @objc public func toggleSidebar(_ sender: Any?) {
        guard let surface = focusedWindow.flatMap(surface) else { return }
        if horizontalTabs {
            preferences.set(false, forKey: "window.tabs.horizontal")
            preferences.set(false, forKey: "window.sidebar.collapsed")
            updateNavigation()
            if !surface.canPin { surface.showOverlay(true) }
        } else if surface.canPin {
            preferences.set(!sidebarCollapsed, forKey: "window.sidebar.collapsed")
            updateNavigation()
        } else {
            surface.showOverlay(!surface.overlay)
        }
    }

    public func hideStart() {
        preferences.set(true, forKey: "window.start.hidden")
        startPanel = nil
        updateNavigation()
    }

    @objc public func toggleStart(_ sender: Any?) {
        if startEnabled { hideStart() } else { preferences.set(false, forKey: "window.start.hidden") }
    }
}

/// 原生标题栏下面的空间。侧栏覆盖时不改变面板几何，启动页也不参与布局持久化。
final class WorkbenchSurface: NSView {
    private unowned let desk: WorkbenchController
    let tiles: TileView
    let sidebar: WindowSidebar
    private let grip = SidebarGrip()
    private var tab: TabLayout?
    private var pendingSidebar: WindowLayout?
    private(set) var start: NSView?
    private(set) var overlay = false
    private(set) var canPin = false
    private var wasCompact: Bool?
    var sidebarAction: String { pinned || overlay ? "收起窗口侧栏" : "显示窗口侧栏" }
    var onSidebarActionChange: ((String) -> Void)?
    var pinned: Bool { canPin && !desk.sidebarCollapsed && !desk.horizontalTabs && start == nil }
    override var isFlipped: Bool { true }

    init(desk: WorkbenchController, id: UUID, tiles: TileView) {
        self.desk = desk
        self.tiles = tiles
        sidebar = WindowSidebar(desk: desk, id: id)
        super.init(frame: .zero)
        addSubview(tiles)
        addSubview(sidebar)
        addSubview(grip)
        sidebar.dismiss = { [weak self] in self?.showOverlay(false) }
        grip.resize = { [weak self] width in
            guard let self else { return }
            self.desk.sidebarWidth = min(width, self.widthLimit)
            self.needsLayout = true
        }
        grip.finish = { [weak desk] in desk?.updateNavigation() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func refresh(_ layout: WindowLayout) {
        if tab?.id != layout.activeTab || desk.horizontalTabs { overlay = false }
        tab = layout.active
        let welcome = desk.startPanel != nil && desk.startPanel == layout.active.focused && layout.active.panels.count == 1
        if welcome, start == nil, let page = desk.makeStart?() {
            start = page
            addSubview(page, positioned: .below, relativeTo: sidebar)
        } else if !welcome, let page = start {
            page.removeFromSuperview()
            start = nil
        }
        pendingSidebar = layout
        needsLayout = true
    }

    func showOverlay(_ value: Bool) {
        guard value != overlay else { return }
        overlay = value
        needsLayout = true
        layoutSubtreeIfNeeded()
        sidebar.layer?.removeAnimation(forKey: "show")
        guard value, window?.isVisible == true else { return }
        let settings = NSWorkspace.shared
        if let fade = Self.sidebarFade(reduceMotion: settings.accessibilityDisplayShouldReduceMotion,
                                       reduceTransparency: settings.accessibilityDisplayShouldReduceTransparency) {
            sidebar.layer?.add(fade, forKey: "show")
        }
    }

    static func sidebarFade(reduceMotion: Bool, reduceTransparency: Bool) -> CABasicAnimation? {
        guard !reduceMotion && !reduceTransparency else { return nil }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0.5
        animation.toValue = 1
        animation.duration = 0.13
        return animation
    }

    /// 比较收窄前后的每个平铺矩形，不能挤掉原本放得下的项目区域或文件列表。
    private var widthLimit: CGFloat {
        guard let tree = tab?.visible else { return bounds.width - 520 }
        let full = bounds.insetBy(dx: TileMetrics.gap, dy: TileMetrics.gap)
        var limit = bounds.width - 760
        for frame in tree.measure(in: full, gap: TileMetrics.gap).panels {
            let views = desk.content(frame.id)?.views
            var minimum = TileMetrics.manualMinimum.width
            if let views {
                let comparison = views.arrangement.comparesFiles
                let threshold: CGFloat = comparison ? 1006 : 522
                if frame.frame.width >= (comparison ? 982 : threshold) { minimum = threshold }
            }
            let fraction = max(0.01, frame.frame.width / max(1, full.width))
            limit = min(limit, (frame.frame.width - minimum) / fraction)
        }
        return floor(limit)
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let width = desk.sidebarWidth
        let margin: CGFloat = wasCompact == true ? NavigationMetrics.hysteresis : 0
        canPin = bounds.width >= NavigationMetrics.threshold + margin && width + margin <= widthLimit && start == nil
        wasCompact = !canPin
        if pinned || desk.horizontalTabs { overlay = false }
        let hidden = !pinned && !overlay
        if hidden != sidebar.isHidden { onSidebarActionChange?(sidebarAction) }
        sidebar.isHidden = hidden
        if !sidebar.isHidden, let pendingSidebar {
            self.pendingSidebar = nil
            sidebar.update(pendingSidebar)
        }
        grip.isHidden = !pinned
        sidebar.frame = NSRect(x: 0, y: 0, width: min(width, bounds.width - 28), height: bounds.height)
        grip.frame = NSRect(x: width - 3, y: 0, width: 6, height: bounds.height)
        let left = pinned ? width : 0
        let top = start == nil ? 0 : min(370, floor(bounds.height * 0.49))
        start?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        tiles.frame = NSRect(x: left, y: top, width: bounds.width - left, height: bounds.height - top)
    }
}

private final class SidebarGrip: NSView {
    var resize: ((CGFloat) -> Void)?
    var finish: (() -> Void)?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { resize?(NavigationMetrics.sidebar); finish?() }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let superview else { return }
        resize?(superview.convert(event.locationInWindow, from: nil).x)
    }
    override func mouseUp(with event: NSEvent) { finish?() }
}
