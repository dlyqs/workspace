import CoreGraphics
import Foundation

/// 面板的可恢复描述。只含类型、目录和连接引用，不含终端内容或命令。
public struct PanelDescriptor: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: Codable, Equatable, Sendable {
        case terminal(directory: String?)
        case ssh(profileID: UUID)
        case accounts
        case git(project: String)
        case changes(project: String)
        case file(project: String, path: String)

        public var project: String? {
            switch self {
            case let .git(project), let .changes(project), let .file(project, _): project
            default: nil
            }
        }
    }

    public let id: UUID
    public var kind: Kind

    public init(id: UUID = UUID(), kind: Kind) { self.id = id; self.kind = kind }
}

public enum SplitAxis: String, Codable, Sendable { case horizontal, vertical }

public enum Edge: String, Codable, Sendable, CaseIterable {
    case left, right, top, bottom

    public var axis: SplitAxis { self == .left || self == .right ? .horizontal : .vertical }
    public var isLeading: Bool { self == .left || self == .top }
}

public indirect enum LayoutNode: Codable, Equatable, Sendable {
    case panel(PanelDescriptor)
    case split(Split)

    /// 同一方向的相邻面板放在同一层，因此子节点不会与父节点同向。
    public struct Split: Codable, Equatable, Sendable {
        public var id: UUID
        public var axis: SplitAxis
        public var children: [LayoutNode]
        public var fractions: [Double]

        public init(id: UUID = UUID(), axis: SplitAxis, children: [LayoutNode], fractions: [Double]) {
            self.id = id
            self.axis = axis
            self.children = children
            self.fractions = fractions
        }
    }

    public var panels: [PanelDescriptor] {
        switch self {
        case let .panel(panel): [panel]
        case let .split(split): split.children.flatMap(\.panels)
        }
    }

    public func contains(_ id: UUID) -> Bool { panels.contains { $0.id == id } }

    /// 结构相同而比例不同时无需重建视图。
    public func hasSameStructure(as other: LayoutNode) -> Bool {
        switch (self, other) {
        case let (.panel(a), .panel(b)): a.id == b.id
        case let (.split(a), .split(b)):
            a.id == b.id && a.axis == b.axis && a.children.count == b.children.count
                && zip(a.children, b.children).allSatisfy { $0.hasSameStructure(as: $1) }
        default: false
        }
    }

    func inserting(_ panel: PanelDescriptor, at edge: Edge, of target: UUID) -> LayoutNode {
        switch self {
        case let .panel(existing):
            guard existing.id == target else { return self }
            let children: [LayoutNode] = edge.isLeading ? [.panel(panel), self] : [self, .panel(panel)]
            return .split(Split(axis: edge.axis, children: children, fractions: [0.5, 0.5]))
        case var .split(split):
            guard let index = split.children.firstIndex(where: { $0.contains(target) }) else { return self }
            if split.axis == edge.axis, case .panel = split.children[index] {
                let half = split.fractions[index] / 2
                split.fractions[index] = half
                let position = edge.isLeading ? index : index + 1
                split.children.insert(.panel(panel), at: position)
                split.fractions.insert(half, at: position)
            } else {
                split.children[index] = split.children[index].inserting(panel, at: edge, of: target)
            }
            return .split(split)
        }
    }

    func removing(_ id: UUID) -> LayoutNode? {
        switch self {
        case let .panel(panel): return panel.id == id ? nil : self
        case var .split(split):
            guard let index = split.children.firstIndex(where: { $0.contains(id) }) else { return self }
            if let child = split.children[index].removing(id) {
                split.children[index] = child
            } else {
                split.children.remove(at: index)
                split.fractions.remove(at: index)
            }
            return LayoutNode.split(split).normalized()
        }
    }

    func updating(_ id: UUID, _ change: (inout PanelDescriptor) -> Void) -> LayoutNode {
        switch self {
        case var .panel(panel):
            if panel.id == id { change(&panel) }
            return .panel(panel)
        case var .split(split):
            split.children = split.children.map { $0.updating(id, change) }
            return .split(split)
        }
    }

    func mappingSplits(_ change: (inout Split) -> Void) -> LayoutNode {
        guard case var .split(split) = self else { return self }
        change(&split)
        split.children = split.children.map { $0.mappingSplits(change) }
        return .split(split)
    }

    /// 合并单子节点与同向嵌套，修复无效比例。读取外部文件和删除面板后都会调用。
    func normalized() -> LayoutNode? {
        guard case var .split(split) = self else { return self }
        let valid = split.fractions.count == split.children.count
            && split.fractions.allSatisfy { $0.isFinite && $0 > 0 }
        let fractions = valid ? split.fractions : split.children.map { _ in 1 }
        var children: [LayoutNode] = [], sizes: [Double] = []
        for (child, size) in zip(split.children, fractions) {
            guard let child = child.normalized() else { continue }
            if case let .split(inner) = child, inner.axis == split.axis {
                children += inner.children
                sizes += inner.fractions.map { $0 * size }
            } else {
                children.append(child)
                sizes.append(size)
            }
        }
        guard children.count > 1 else { return children.first }
        let total = sizes.reduce(0, +)
        split.children = children
        split.fractions = sizes.map { $0 / total }
        return .split(split)
    }

    /// 单位正方形内的位置，原点在左上角。
    public func frames(in rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> [(id: UUID, frame: CGRect)] {
        switch self {
        case let .panel(panel): return [(panel.id, rect)]
        case let .split(split):
            var offset = 0.0
            return zip(split.children, split.fractions).flatMap { child, fraction in
                defer { offset += fraction }
                let frame = split.axis == .horizontal
                    ? CGRect(x: rect.minX + rect.width * offset, y: rect.minY, width: rect.width * fraction, height: rect.height)
                    : CGRect(x: rect.minX, y: rect.minY + rect.height * offset, width: rect.width, height: rect.height * fraction)
                return child.frames(in: frame)
            }
        }
    }

    public func minimumSize(panel: CGSize, divider: CGFloat) -> CGSize {
        guard case let .split(split) = self else { return panel }
        let sizes = split.children.map { $0.minimumSize(panel: panel, divider: divider) }
        let gaps = divider * CGFloat(sizes.count - 1)
        return split.axis == .horizontal
            ? CGSize(width: sizes.map(\.width).reduce(gaps, +), height: sizes.map(\.height).max() ?? 0)
            : CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).reduce(gaps, +))
    }
}

public struct WindowLayout: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var root: LayoutNode
    public var focused: UUID
    public var zoomed: UUID?
    public var frame: CGRect?
    public var sidebarCollapsed: Bool
    /// 窗口当前项目的目录。
    public var project: String?

    public init(id: UUID = UUID(), panel: PanelDescriptor, frame: CGRect? = nil, sidebarCollapsed: Bool = false) {
        self.id = id
        root = .panel(panel)
        focused = panel.id
        self.frame = frame
        self.sidebarCollapsed = sidebarCollapsed
    }
}

/// 全部窗口的布局。所有结构变化都在这里完成，界面只负责呈现。
public struct WorkspaceLayout: Codable, Equatable, Sendable {
    public private(set) var windows: [WindowLayout] = []

    public init() {}

    public func window(containing panel: UUID) -> WindowLayout? { windows.first { $0.root.contains(panel) } }
    public func window(_ id: UUID) -> WindowLayout? { windows.first { $0.id == id } }
    public var panels: [PanelDescriptor] { windows.flatMap(\.root.panels) }

    @discardableResult
    public mutating func openWindow(_ panel: PanelDescriptor, frame: CGRect? = nil) -> UUID {
        let window = WindowLayout(panel: panel, frame: frame)
        windows.append(window)
        return window.id
    }

    public mutating func insert(_ panel: PanelDescriptor, at edge: Edge, of target: UUID) {
        guard !panels.contains(where: { $0.id == panel.id }) else { return }
        change(containing: target) {
            $0.root = $0.root.inserting(panel, at: edge, of: target)
            $0.focused = panel.id
            $0.zoomed = nil
        }
    }

    public mutating func remove(_ panel: UUID) {
        guard let index = windows.firstIndex(where: { $0.root.contains(panel) }) else { return }
        let next = neighborForClosing(panel, in: windows[index].root)
        guard let root = windows[index].root.removing(panel) else {
            windows.remove(at: index)
            return
        }
        windows[index].root = root
        if windows[index].zoomed == panel { windows[index].zoomed = nil }
        if windows[index].focused == panel { windows[index].focused = next ?? root.panels[0].id }
    }

    /// 移动到另一面板旁，可跨窗口。面板标识不变，因此会话不会重启。
    public mutating func move(_ panel: UUID, to edge: Edge, of target: UUID) {
        guard panel != target, let descriptor = panels.first(where: { $0.id == panel }),
              window(containing: target) != nil else { return }
        remove(panel)
        insert(descriptor, at: edge, of: target)
    }

    /// 已经独占一个窗口时返回 nil。
    @discardableResult
    public mutating func moveToNewWindow(_ panel: UUID, frame: CGRect? = nil) -> UUID? {
        guard let source = window(containing: panel), source.root.panels.count > 1,
              let descriptor = source.root.panels.first(where: { $0.id == panel }) else { return nil }
        remove(panel)
        return openWindow(descriptor, frame: frame)
    }

    public mutating func removeWindow(_ id: UUID) { windows.removeAll { $0.id == id } }

    public mutating func focus(_ panel: UUID) {
        change(containing: panel) {
            $0.focused = panel
            if $0.zoomed != nil { $0.zoomed = panel }
        }
    }

    public mutating func toggleZoom(_ panel: UUID) {
        change(containing: panel) {
            $0.focused = panel
            $0.zoomed = $0.zoomed == nil && $0.root.panels.count > 1 ? panel : nil
        }
    }

    public mutating func setFractions(_ fractions: [Double], split id: UUID) {
        guard fractions.allSatisfy({ $0.isFinite && $0 > 0 }) else { return }
        let total = fractions.reduce(0, +)
        for index in windows.indices {
            windows[index].root = windows[index].root.mappingSplits {
                if $0.id == id, $0.children.count == fractions.count { $0.fractions = fractions.map { $0 / total } }
            }
        }
    }

    public mutating func equalize(window id: UUID) {
        change(window: id) {
            $0.zoomed = nil
            $0.root = $0.root.mappingSplits { split in
                split.fractions = split.children.map { _ in 1 / Double(split.children.count) }
            }
        }
    }

    public mutating func updatePanel(_ id: UUID, kind: PanelDescriptor.Kind) {
        change(containing: id) { $0.root = $0.root.updating(id) { $0.kind = kind } }
    }

    public mutating func setFrame(_ frame: CGRect, window id: UUID) { change(window: id) { $0.frame = frame } }
    public mutating func setProject(_ path: String?, window id: UUID) { change(window: id) { $0.project = path } }
    public mutating func setSidebarCollapsed(_ value: Bool, window id: UUID) {
        change(window: id) { $0.sidebarCollapsed = value }
    }

    /// 指定方向上与当前面板重叠最多的最近面板。
    public func neighbor(of panel: UUID, toward edge: Edge) -> UUID? {
        guard let frames = window(containing: panel)?.root.frames(),
              let origin = frames.first(where: { $0.id == panel })?.frame else { return nil }
        let tolerance = 1e-6
        func distance(_ frame: CGRect) -> CGFloat {
            switch edge {
            case .left: origin.minX - frame.maxX
            case .right: frame.minX - origin.maxX
            case .top: origin.minY - frame.maxY
            case .bottom: frame.minY - origin.maxY
            }
        }
        func overlap(_ frame: CGRect) -> CGFloat {
            edge.axis == .horizontal
                ? min(origin.maxY, frame.maxY) - max(origin.minY, frame.minY)
                : min(origin.maxX, frame.maxX) - max(origin.minX, frame.minX)
        }
        return frames
            .filter { $0.id != panel && distance($0.frame) >= -tolerance && overlap($0.frame) > tolerance }
            .min { a, b in
                let first = distance(a.frame), second = distance(b.frame)
                return abs(first - second) > tolerance ? first < second : overlap(a.frame) > overlap(b.frame)
            }?.id
    }

    /// 修复读取到的布局：去除重复面板与空节点，重置失效的焦点和放大状态。
    public func validated() -> WorkspaceLayout {
        var result = WorkspaceLayout()
        var seen = Set<UUID>(), windowIDs = Set<UUID>()
        for var window in windows where windowIDs.insert(window.id).inserted {
            var ids = Set<UUID>()
            // 同一窗口内重复的标识无法安全拆开，整窗放弃。
            guard window.root.panels.allSatisfy({ ids.insert($0.id).inserted }),
                  ids.isDisjoint(with: seen), let root = window.root.normalized() else { continue }
            seen.formUnion(ids)
            window.root = root
            if !ids.contains(window.focused) { window.focused = root.panels[0].id }
            if let zoomed = window.zoomed, !ids.contains(zoomed) || ids.count == 1 { window.zoomed = nil }
            if let frame = window.frame,
               ![frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite) || frame.width < 100 || frame.height < 100 {
                window.frame = nil
            }
            result.windows.append(window)
        }
        return result
    }

    private func neighborForClosing(_ panel: UUID, in root: LayoutNode) -> UUID? {
        let ids = root.panels.map(\.id)
        guard let index = ids.firstIndex(of: panel), ids.count > 1 else { return nil }
        return index > 0 ? ids[index - 1] : ids[1]
    }

    private mutating func change(containing panel: UUID, _ body: (inout WindowLayout) -> Void) {
        guard let index = windows.firstIndex(where: { $0.root.contains(panel) }) else { return }
        body(&windows[index])
    }

    private mutating func change(window id: UUID, _ body: (inout WindowLayout) -> Void) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        body(&windows[index])
    }
}
