import AccountsKit
import AppKit
import SwiftUI
import WorkbenchKit
import WorkspaceCore

@MainActor
final class AccountsPanel: PanelContent {
    let view: NSView
    var onChange: (() -> Void)?
    let title = "账号"
    let symbol = "person.crop.circle"
    let restorableKind = PanelDescriptor.Kind.accounts
    private let model: AccountsModel

    init(model: AccountsModel) {
        self.model = model
        let tracker = VisibilityView(content: NSHostingView(rootView: AccountsView(model: model)))
        view = tracker
        tracker.onChange = { [weak self] visible in
            guard let self else { return }
            self.model.setVisible(visible, panel: self)
        }
    }

    func systemDidWake() { model.reschedule() }
    func close() async { model.setVisible(false, panel: self) }
}

/// 报告内容是否真正可见。窗口被完全遮挡、最小化或面板移出窗口时，自动刷新随之停止。
private final class VisibilityView: NSView {
    var onChange: ((Bool) -> Void)?
    private var isShown = false

    init(content: NSView) {
        super.init(frame: .zero)
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(update), name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); update() }
    override func viewDidHide() { super.viewDidHide(); update() }
    override func viewDidUnhide() { super.viewDidUnhide(); update() }

    @objc private func update() {
        let visible = window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
        guard visible != isShown else { return }
        isShown = visible
        onChange?(visible)
    }
}
