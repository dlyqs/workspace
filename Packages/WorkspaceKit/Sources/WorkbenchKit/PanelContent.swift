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

/// 面板内容。生命周期跟随面板标识，移动、分屏和切换窗口都不会重建。
@MainActor
public protocol PanelContent: AnyObject, Sendable {
    var view: NSView { get }
    var focusView: NSView { get }
    var title: String { get }
    var status: PanelStatus? { get }
    /// 写入布局文件的描述，例如终端的当前目录。
    var restorableKind: PanelDescriptor.Kind { get }
    /// 需要确认才能关闭的原因。
    var closeWarning: String? { get }
    var onChange: (() -> Void)? { get set }
    func activate()
    func systemDidWake()
    func close() async
}

public extension PanelContent {
    var focusView: NSView { view }
    var status: PanelStatus? { nil }
    var closeWarning: String? { nil }
    func activate() {}
    func systemDidWake() {}
    func close() async {}
}
