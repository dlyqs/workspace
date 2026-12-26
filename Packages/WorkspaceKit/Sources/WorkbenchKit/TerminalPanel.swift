import AppKit
import TerminalKit
import WorkspaceCore

@MainActor
public final class TerminalPanel: PanelContent {
    public let session = TerminalSession()
    public var onChange: (() -> Void)?
    private var directory: String?
    let tabTitle: String

    public init(directory: String?) {
        self.directory = directory
        tabTitle = directory.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 } ?? "终端"
        session.onStateChange = { [weak self] _ in self?.onChange?() }
        session.onTitleChange = { [weak self] _ in self?.onChange?() }
    }

    public var view: NSView { session.view }
    public var title: String { session.title.isEmpty ? "终端" : session.title }
    public var symbol: String { "terminal" }
    public var restorableKind: PanelDescriptor.Kind { .terminal(directory: currentDirectory) }
    public var splitKind: PanelDescriptor.Kind { restorableKind }
    public var hasEnded: Bool { if case .exited = session.state { true } else { false } }
    public var closeWarning: String? { session.foregroundProgram.map { "“\($0)”仍在运行" } }

    public var currentDirectory: String? {
        if let current = session.workingDirectory { directory = current }
        return directory
    }

    public var status: PanelStatus? {
        guard case let .exited(code) = session.state else { return nil }
        let text = code.map { $0 == 0 ? "已结束" : "已结束，退出码 \($0)" } ?? "已中断"
        return PanelStatus(text, level: code == 0 ? .normal : .attention, action: ("重新打开", { [weak self] in self?.launch() }))
    }

    public func activate() { if session.state == .idle { launch() } }
    public func close() async { await session.close() }
    private func launch() { session.launch(.loginShell(directory: directory)) }
}
