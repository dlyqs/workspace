import AppKit
import SwiftTerm

/// 终端背景色可能与窗口外观相反，确保按钮文字下方有同一外观的实底。
private final class LatestOutputButton: NSButton {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        NSColor.textBackgroundColor.withAlphaComponent(1).setFill()
        path.fill()
        let tint = isHighlighted ? NSColor.controlAccentColor : NSColor.labelColor
        tint.withAlphaComponent(isHighlighted ? 0.3 : 0.08).setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.stroke()
        super.draw(dirtyRect)
    }
}

/// 三种终端共用原有第一响应者，按钮叠在回滚内容上，不改变 PTY 的行列数。
public final class WorkspaceTerminalView: LocalProcessTerminalView {
    private var originalFont: NSFont?
    private(set) var latestButton: NSButton?

    func updateScrollIndicator(position: Double) {
        guard (position < 1 || latestButton?.isHidden == false), canScroll, scrollPosition < 1 else {
            if let button = latestButton, !button.isHidden { button.isHidden = true }
            return
        }
        if latestButton == nil {
            let button = LatestOutputButton(title: "回到最新", target: self, action: #selector(returnToLatest(_:)))
            button.image = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.isBordered = false
            button.contentTintColor = .labelColor
            button.refusesFirstResponder = true
            button.toolTip = "回到最新输出"
            button.setAccessibilityLabel("回到最新输出")
            addSubview(button)
            latestButton = button
            needsLayout = true
        }
        if let button = latestButton, button.isHidden { button.isHidden = false }
    }

    public override func layout() {
        super.layout()
        guard let button = latestButton else { return }
        let short = bounds.width < 136
        button.imagePosition = short ? .imageOnly : .imageLeading
        let width: CGFloat = short ? 36 : 104
        button.frame = NSRect(x: max(0, (bounds.width - width) / 2), y: isFlipped ? bounds.height - 44 : 12,
                              width: width, height: 32)
    }

    @objc public func returnToLatest(_ sender: Any?) {
        guard canScroll else { latestButton?.isHidden = true; return }
        scroll(toPosition: 1)
        latestButton?.isHidden = true
        window?.makeFirstResponder(self)
    }

    @objc public func increaseTerminalFont(_ sender: Any?) { resizeFont(by: 1) }
    @objc public func decreaseTerminalFont(_ sender: Any?) { resizeFont(by: -1) }
    @objc public func resetTerminalFont(_ sender: Any?) { resizeFont(by: 0) }

    private func resizeFont(by step: CGFloat) {
        // SwiftTerm 设置 font 会清空选区。选择或组字时保留原文。
        guard !selectionActive, !hasMarkedText() else { return }
        let base = originalFont ?? font
        originalFont = base
        let size = step == 0 ? base.pointSize : min(32, max(10, font.pointSize + step))
        guard size != font.pointSize else { return }
        let row = canScroll && scrollPosition < 1 ? terminalStateSnapshot().viewportRow : nil
        font = NSFontManager.shared.convert(base, toSize: size)
        if let row { scrollTo(row: row) }
        updateScrollIndicator(position: scrollPosition)
    }

    public override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(returnToLatest(_:)): return canScroll && scrollPosition < 1
        case #selector(increaseTerminalFont(_:)), #selector(decreaseTerminalFont(_:)), #selector(resetTerminalFont(_:)):
            guard !selectionActive, !hasMarkedText() else { return false }
            if item.action == #selector(increaseTerminalFont(_:)) { return font.pointSize < 32 }
            if item.action == #selector(decreaseTerminalFont(_:)) { return font.pointSize > 10 }
            return originalFont.map { $0.pointSize != font.pointSize } ?? false
        default: return super.validateUserInterfaceItem(item)
        }
    }
}
