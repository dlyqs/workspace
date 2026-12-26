import AppKit
import GitKit
import SwiftUI

/// 两个原生文本视图保留查找和复制能力。纵向共用视口，横向可各自滚动。
struct DiffColumns: NSViewRepresentable {
    let columns: SplitDiff
    let identity: String
    let position: DiffPosition
    let open: ((GitDiff.Line) -> Void)?

    func makeNSView(context: Context) -> NSStackView {
        let divider = NSBox()
        divider.boxType = .separator
        let left = CodeContainer(), right = CodeContainer()
        left.textView.setAccessibilityLabel("旧版本")
        right.textView.setAccessibilityLabel("新版本")
        let stack = NSStackView(views: [left, divider, right])
        stack.orientation = .horizontal
        stack.spacing = 0
        stack.distribution = .fill
        stack.alignment = .height
        left.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        return stack
    }

    func updateNSView(_ stack: NSStackView, context: Context) {
        guard let left = stack.arrangedSubviews.first as? CodeContainer,
              let right = stack.arrangedSubviews.last as? CodeContainer else { return }
        var jump = position.jump
        if columns.split.indices.contains(jump.line - 1) { jump.line = columns.split[jump.line - 1] }
        func configure(_ pane: CodeContainer, _ content: CodeContent, _ other: CodeContainer) {
            pane.onOpenLine = open
            pane.onScroll = { [weak other] top in
                other?.scroll(toLine: top)
                if columns.unified.indices.contains(Int(top) - 1) { position.scrolled(Double(columns.unified[Int(top) - 1])) }
            }
            pane.show(content, identity: identity)
            pane.follow(jump)
        }
        configure(left, columns.left, right)
        configure(right, columns.right, left)
    }
}
