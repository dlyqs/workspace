import AppKit
import WorkspaceCore

public struct PanelStatus {
    public enum Level { case normal, attention, problem }
    public var text: String
    public var level: Level
    public var action: (title: String, perform: @MainActor () -> Void)?

    public init(_ text: String, level: Level = .normal, action: (title: String, perform: @MainActor () -> Void)? = nil) {
        self.text = text
        self.level = level
        self.action = action
    }
}

/// 项目窗口标题栏所需的状态与操作。
public struct PanelViews {
    public var available: [ProjectView]
    public var current: ProjectView
    public var isPinned: Bool
    public var branch: String?
    public var visible: Set<ProjectView>
    public var arrangement: ProjectArrangement
    public var layouts: [ProjectArrangement]
    public var arrange: @MainActor (ProjectArrangement) -> Void
    public var select: @MainActor (ProjectView) -> Void
    public var togglePin: @MainActor () -> Void
    public var showBranches: @MainActor (_ anchor: NSView) -> Void

    public init(available: [ProjectView], current: ProjectView, isPinned: Bool, branch: String?, select: @escaping @MainActor (ProjectView) -> Void,
                togglePin: @escaping @MainActor () -> Void, showBranches: @escaping @MainActor (NSView) -> Void,
                visible: Set<ProjectView> = [], arrangement: ProjectArrangement = .single, layouts: [ProjectArrangement] = [],
                arrange: @escaping @MainActor (ProjectArrangement) -> Void = { _ in }) {
        self.visible = visible
        self.arrangement = arrangement
        self.layouts = layouts
        self.arrange = arrange
        self.available = available
        self.current = current
        self.isPinned = isPinned
        self.branch = branch
        self.select = select
        self.togglePin = togglePin
        self.showBranches = showBranches
    }
}

/// 面板内容。生命周期跟随面板标识，移动、分屏和切换标签页都不会重建。首次显示时才创建。
@MainActor
public protocol PanelContent: AnyObject, Sendable {
    var view: NSView { get }
    var focusView: NSView { get }
    var title: String { get }
    var symbol: String { get }
    var status: PanelStatus? { get }
    /// 可切换视图的内容才有。
    var views: PanelViews? { get }
    /// 写入布局文件的描述，例如终端的当前目录。
    var restorableKind: PanelDescriptor.Kind { get }
    /// 从此面板分屏时打开的内容。
    var splitKind: PanelDescriptor.Kind { get }
    /// 需要确认才能关闭的原因。
    var closeWarning: String? { get }
    /// 程序已结束或连接已断开。
    var hasEnded: Bool { get }
    var onChange: (() -> Void)? { get set }
    func canNavigateReading(forward: Bool) -> Bool
    func navigateReading(forward: Bool)
    func focusEntered(_ view: NSView, byClick: Bool)
    func activate()
    func systemDidWake()
    func close() async
}

public extension PanelContent {
    var focusView: NSView { view }
    var symbol: String { "macwindow" }
    var status: PanelStatus? { nil }
    var views: PanelViews? { nil }
    var splitKind: PanelDescriptor.Kind { .terminal(directory: nil) }
    var closeWarning: String? { nil }
    var hasEnded: Bool { false }
    func canNavigateReading(forward: Bool) -> Bool { false }
    func navigateReading(forward: Bool) {}
    func focusEntered(_ view: NSView, byClick: Bool) {}
    func activate() {}
    func systemDidWake() {}
    func close() async {}
}
