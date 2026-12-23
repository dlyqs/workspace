import AppKit
import WorkspaceCore

enum PanelMetrics {
    static let minimumSize = CGSize(width: 240, height: 120)
    static let divider: CGFloat = 1
}

/// 按比例分配空间的分屏容器。拖动分隔线后把新比例回传给布局。
final class SplitView: NSSplitView {
    private let axis: SplitAxis
    private let minimums: [CGFloat]
    private let onResize: ([Double]) -> Void
    private var fractions: [Double]
    private let coordinator = SplitCoordinator()

    init(split: LayoutNode.Split, children: [NSView], onResize: @escaping ([Double]) -> Void) {
        axis = split.axis
        fractions = split.fractions
        minimums = split.children.map {
            let size = $0.minimumSize(panel: PanelMetrics.minimumSize, divider: PanelMetrics.divider)
            return split.axis == .horizontal ? size.width : size.height
        }
        self.onResize = onResize
        super.init(frame: .zero)
        isVertical = split.axis == .horizontal
        dividerStyle = .thin
        delegate = coordinator
        children.forEach(addArrangedSubview)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func apply(_ fractions: [Double]) {
        guard fractions != self.fractions, fractions.count == arrangedSubviews.count else { return }
        self.fractions = fractions
        adjustSubviews()
    }

    fileprivate func layoutChildren() {
        let total = (axis == .horizontal ? bounds.width : bounds.height) - dividerThickness * CGFloat(arrangedSubviews.count - 1)
        let sizes = Self.distribute(total: max(0, total), fractions: fractions, minimums: minimums)
        var offset: CGFloat = 0
        for (view, size) in zip(arrangedSubviews, sizes) {
            view.frame = axis == .horizontal
                ? NSRect(x: offset, y: 0, width: size, height: bounds.height)
                : NSRect(x: 0, y: offset, width: bounds.width, height: size)
            offset += size + dividerThickness
        }
    }

    /// 先保证每格最小尺寸，剩余空间按比例分配。总空间不足时按最小尺寸等比缩小。
    static func distribute(total: CGFloat, fractions: [Double], minimums: [CGFloat]) -> [CGFloat] {
        let required = minimums.reduce(0, +)
        guard total > required else { return minimums.map { required > 0 ? $0 / required * total : 0 } }
        var fixed = Set<Int>()
        while true {
            let free = total - fixed.map { minimums[$0] }.reduce(0, +)
            let weight = fractions.indices.filter { !fixed.contains($0) }.map { fractions[$0] }.reduce(0, +)
            let sizes: [CGFloat] = fractions.indices.map { fixed.contains($0) ? minimums[$0] : free * CGFloat(fractions[$0] / weight) }
            let short = sizes.indices.filter { !fixed.contains($0) && sizes[$0] < minimums[$0] - 0.01 }
            if short.isEmpty { return sizes }
            fixed.formUnion(short)
        }
    }

    fileprivate func minimumPosition(ofDividerAt index: Int) -> CGFloat {
        let frame = arrangedSubviews[index].frame
        return (axis == .horizontal ? frame.minX : frame.minY) + minimums[index]
    }

    fileprivate func maximumPosition(ofDividerAt index: Int) -> CGFloat {
        let frame = arrangedSubviews[index + 1].frame
        return (axis == .horizontal ? frame.maxX : frame.maxY) - minimums[index + 1] - dividerThickness
    }

    fileprivate func dividerMoved() {
        let sizes = arrangedSubviews.map { Double(axis == .horizontal ? $0.frame.width : $0.frame.height) }
        let total = sizes.reduce(0, +)
        guard total > 0, sizes.allSatisfy({ $0 > 0 }) else { return }
        fractions = sizes.map { $0 / total }
        onResize(fractions)
    }
}

/// NSSplitView 会把 `respondsToSelector:` 转给 delegate，视图自任 delegate 会无限递归。
private final class SplitCoordinator: NSObject, NSSplitViewDelegate {
    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        (splitView as? SplitView)?.layoutChildren()
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        (splitView as? SplitView)?.minimumPosition(ofDividerAt: index) ?? proposed
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        (splitView as? SplitView)?.maximumPosition(ofDividerAt: index) ?? proposed
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        // 只有拖动分隔线时才带有该键，窗口缩放不改变比例。
        guard notification.userInfo?["NSSplitViewDividerIndex"] != nil else { return }
        (notification.object as? SplitView)?.dividerMoved()
    }
}
