import AppKit
import WorkspaceCore
@testable import WorkbenchKit

// 与 TerminalTests 的 150 pt 长标题样本保持一致，两个版本均在不可见窗口绘制。
@MainActor private final class HeaderStub: PanelContent {
    let view = NSView()
    var title: String
    var symbol: String { "folder" }
    var status: PanelStatus? = PanelStatus("连接中断", level: .problem, action: ("重新连接", {}))
    let restorableKind: PanelDescriptor.Kind
    var onChange: (() -> Void)?
    var pinned = false
    init(name: String, kind: PanelDescriptor.Kind) { title = name; restorableKind = kind }
    var views: PanelViews? {
        PanelViews(available: [.terminal, .files, .git], current: .files, isPinned: pinned, branch: "feature/很长的分支名称-tiling-windows", select: { _ in }, togglePin: {}, showBranches: { _ in })
    }
}

_ = NSApplication.shared
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 150, height: 48),
                      styleMask: [.borderless], backing: .buffered, defer: true)
window.appearance = NSAppearance(named: .aqua)
private let stub = HeaderStub(name: String(repeating: "重名项目与很长的中文标题", count: 6), kind: .accounts)
let panel = PanelView(panelID: UUID(), content: stub)
window.contentView = panel
window.layoutIfNeeded()
panel.layoutSubtreeIfNeeded()
panel.update(isFocused: true, isZoomed: false, isAlone: false)
panel.layoutSubtreeIfNeeded()
precondition(!window.isVisible && panel.frame.width == 150)
let image = panel.bitmapImageRepForCachingDisplay(in: panel.bounds)!
panel.cacheDisplay(in: panel.bounds, to: image)
try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
