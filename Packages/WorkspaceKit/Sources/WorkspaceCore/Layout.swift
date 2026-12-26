import CoreGraphics
import Foundation

public enum ProjectView: String, Codable, Sendable, CaseIterable {
    case terminal, files, git

    public var title: String {
        switch self {
        case .terminal: "终端"
        case .files: "文件"
        case .git: "Git"
        }
    }
}

public enum GitSection: String, Codable, Sendable, CaseIterable { case changes, log }

public enum ProjectArrangement: String, CaseIterable, Sendable {
    case single, contentTerminal, comparison, comparisonTerminal

    public var comparesFiles: Bool { self == .comparison || self == .comparisonTerminal }
    public var hasTerminal: Bool { self == .contentTerminal || self == .comparisonTerminal }

    public var title: String {
        switch self {
        case .single: "单视图"
        case .contentTerminal: "内容 + 终端"
        case .comparison: "文件 + Git"
        case .comparisonTerminal: "文件 + Git + 终端"
        }
    }

    public static func terminalFraction(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return 1.0 / 3 }
        return min(0.75, max(0.18, value))
    }
}

/// 项目窗口的可恢复状态。
public struct ProjectPane: Codable, Equatable, Sendable {
    public var path: String
    public var view: ProjectView
    /// 固定后隐藏切换控件，只显示 `view`。
    public var isPinned = false
    public var section = GitSection.changes
    public var file: String?
    /// 终端当前目录。为 nil 时使用项目目录。
    public var directory: String?

    // v2 的可选扩展。用原始值保存，以便未知模式只回退这个面板。
    private var arrangementName: String?
    public var arrangement: ProjectArrangement {
        get { isPinned ? .single : arrangementName.flatMap(ProjectArrangement.init(rawValue:)) ?? .single }
        set { arrangementName = newValue == .single ? nil : newValue.rawValue }
    }
    public var fileFraction: Double?
    public var terminalFraction: Double?
    public var terminalCollapsed: Bool?
    public var previousRegion: ProjectView?
    public var lastContent: ProjectView?

    public init(path: String, view: ProjectView = .terminal, isPinned: Bool = false, section: GitSection = .changes,
                file: String? = nil, directory: String? = nil) {
        self.path = path
        self.view = view
        self.isPinned = isPinned
        self.section = section
        self.file = file
        self.directory = directory
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        path = try fields.decode(String.self, forKey: .path)
        view = try fields.decode(ProjectView.self, forKey: .view)
        isPinned = try fields.decode(Bool.self, forKey: .isPinned)
        section = try fields.decode(GitSection.self, forKey: .section)
        file = try fields.decodeIfPresent(String.self, forKey: .file)
        directory = try fields.decodeIfPresent(String.self, forKey: .directory)
        // 新字段单独容错，避免一个未知的新区域或损坏的比例隔离整份 v2。
        arrangementName = try? fields.decode(String.self, forKey: .arrangementName)
        fileFraction = try? fields.decode(Double.self, forKey: .fileFraction)
        terminalFraction = try? fields.decode(Double.self, forKey: .terminalFraction)
        terminalCollapsed = try? fields.decode(Bool.self, forKey: .terminalCollapsed)
        previousRegion = try? fields.decode(ProjectView.self, forKey: .previousRegion)
        lastContent = try? fields.decode(ProjectView.self, forKey: .lastContent)
    }
}

/// 面板的可恢复描述。只含类型、目录和连接引用，不含终端内容或命令。
public struct PanelDescriptor: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case terminal(directory: String?)
        case ssh(profileID: UUID)
        case accounts
        case project(ProjectPane)
        /// 刚新增、尚未选择内容的窗口。
        case blank
    }

    public let id: UUID
    public var kind: Kind

    public init(id: UUID = UUID(), kind: Kind) { self.id = id; self.kind = kind }
}

extension PanelDescriptor.Kind: Codable {
    /// 第 1 版布局中的 Git、变更和文件面板读取为对应视图的项目窗口，写入时不再使用。
    private enum Stored: Codable {
        case terminal(directory: String?)
        case ssh(profileID: UUID)
        case accounts
        case project(ProjectPane)
        case blank
        case git(project: String)
        case changes(project: String)
        case file(project: String, path: String)
    }

    public init(from decoder: any Decoder) throws {
        self = switch try Stored(from: decoder) {
        case let .terminal(directory): .terminal(directory: directory)
        case let .ssh(id): .ssh(profileID: id)
        case .accounts: .accounts
        case let .project(pane): .project(pane)
        case .blank: .blank
        case let .git(project): .project(ProjectPane(path: project, view: .git, section: .log))
        case let .changes(project): .project(ProjectPane(path: project, view: .git, section: .changes))
        case let .file(project, path): .project(ProjectPane(path: project, view: .files, file: path))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        let stored: Stored = switch self {
        case let .terminal(directory): .terminal(directory: directory)
        case let .ssh(id): .ssh(profileID: id)
        case .accounts: .accounts
        case let .project(pane): .project(pane)
        case .blank: .blank
        }
        try stored.encode(to: encoder)
    }
}

public enum SplitAxis: String, Codable, Sendable { case horizontal, vertical }

public enum Edge: String, Codable, Sendable, CaseIterable {
    case left, right, top, bottom

    public var axis: SplitAxis { self == .left || self == .right ? .horizontal : .vertical }
    public var isLeading: Bool { self == .left || self == .top }
}

/// 两块之间可拖动的间隙。
public struct Gutter: Equatable, Sendable {
    public var split: UUID
    /// 位于第 `index` 块之后。
    public var index: Int
    public var axis: SplitAxis
    public var frame: CGRect
    /// 所在层可分配的总长度，不含间隙。
    public var room: CGFloat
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

    public func split(_ id: UUID) -> Split? {
        guard case let .split(split) = self else { return nil }
        return split.id == id ? split : split.children.lazy.compactMap { $0.split(id) }.first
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

    /// 占一整列或一整行，与同方向已有的列或行均分。
    func insertingOuter(_ panel: PanelDescriptor, at edge: Edge) -> LayoutNode {
        var split = Split(axis: edge.axis, children: [self], fractions: [1])
        if case let .split(existing) = self, existing.axis == edge.axis { split = existing }
        let share = 1 / Double(split.children.count + 1), position = edge.isLeading ? 0 : split.children.count
        split.fractions = split.fractions.map { $0 * (1 - share) }
        split.children.insert(.panel(panel), at: position)
        split.fractions.insert(share, at: position)
        return .split(split)
    }

    /// 空出的位置由前一个相邻块补上，没有前一个则由后一个补上，其余尺寸不变。
    func removing(_ id: UUID) -> LayoutNode? {
        switch self {
        case let .panel(panel): return panel.id == id ? nil : self
        case var .split(split):
            guard let index = split.children.firstIndex(where: { $0.contains(id) }) else { return self }
            if let child = split.children[index].removing(id) {
                split.children[index] = child
            } else {
                split.children.remove(at: index)
                let freed = split.fractions.remove(at: index)
                if !split.fractions.isEmpty { split.fractions[max(0, index - 1)] += freed }
            }
            return LayoutNode.split(split).normalized()
        }
    }

    func mappingPanels(_ change: (PanelDescriptor) -> PanelDescriptor) -> LayoutNode {
        switch self {
        case let .panel(panel): return .panel(change(panel))
        case var .split(split):
            split.children = split.children.map { $0.mappingPanels(change) }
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
        // 已经归一的比例保持原值，保存和读取不会累积误差。
        split.fractions = abs(total - 1) < 1e-9 ? sizes : sizes.map { $0 / total }
        return .split(split)
    }

    /// 各块与间隙的位置，原点在左上角。
    public func measure(in rect: CGRect, gap: CGFloat) -> (panels: [(id: UUID, frame: CGRect)], gutters: [Gutter]) {
        guard case let .split(split) = self else { return ([(panels[0].id, rect)], []) }
        let isRow = split.axis == .horizontal, count = split.children.count
        let room = max(0, (isRow ? rect.width : rect.height) - gap * CGFloat(count - 1))
        var offset = isRow ? rect.minX : rect.minY
        var panels: [(id: UUID, frame: CGRect)] = [], gutters: [Gutter] = []
        func slice(_ length: CGFloat) -> CGRect {
            defer { offset += length }
            return isRow ? CGRect(x: offset, y: rect.minY, width: length, height: rect.height)
                : CGRect(x: rect.minX, y: offset, width: rect.width, height: length)
        }
        for index in 0..<count {
            let inner = split.children[index].measure(in: slice(room * split.fractions[index]), gap: gap)
            panels += inner.panels
            gutters += inner.gutters
            if index < count - 1 { gutters.append(Gutter(split: split.id, index: index, axis: split.axis, frame: slice(gap), room: room)) }
        }
        return (panels, gutters)
    }

    /// 单位正方形内的位置。
    public func frames() -> [(id: UUID, frame: CGRect)] { measure(in: CGRect(x: 0, y: 0, width: 1, height: 1), gap: 0).panels }

    public func minimumSize(panel: CGSize, gap: CGFloat) -> CGSize {
        guard case let .split(split) = self else { return panel }
        let sizes = split.children.map { $0.minimumSize(panel: panel, gap: gap) }
        let gaps = gap * CGFloat(sizes.count - 1)
        return split.axis == .horizontal
            ? CGSize(width: sizes.map(\.width).reduce(gaps, +), height: sizes.map(\.height).max() ?? 0)
            : CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).reduce(gaps, +))
    }

    /// 指定方向上与 `panel` 重叠最多的最近一块。
    func neighbor(of panel: UUID, toward edge: Edge, among allowed: [UUID]? = nil) -> UUID? {
        let frames = frames()
        guard let origin = frames.first(where: { $0.id == panel })?.frame else { return nil }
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
            .filter { $0.id != panel && allowed?.contains($0.id) != false && distance($0.frame) >= -tolerance && overlap($0.frame) > tolerance }
            .min { a, b in
                let first = distance(a.frame), second = distance(b.frame)
                return abs(first - second) > tolerance ? first < second : overlap(a.frame) > overlap(b.frame)
            }?.id
    }

    /// 关闭 `panel` 后补位并获得焦点的一块。
    func heir(of panel: UUID) -> UUID? {
        func search(_ node: LayoutNode) -> UUID? {
            guard case let .split(split) = node, let index = split.children.firstIndex(where: { $0.contains(panel) }) else { return nil }
            if case .split = split.children[index] { return search(split.children[index]) }
            let among = split.children[index > 0 ? index - 1 : 1].panels.map(\.id)
            let edge: Edge = split.axis == .horizontal ? (index > 0 ? .left : .right) : (index > 0 ? .top : .bottom)
            return neighbor(of: panel, toward: edge, among: among) ?? among.first
        }
        return search(self)
    }
}
