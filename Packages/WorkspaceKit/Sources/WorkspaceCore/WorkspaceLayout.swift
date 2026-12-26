import CoreGraphics
import Foundation

public enum TileMetrics {
    public static let gap: CGFloat = 6
    /// 自动选位时分出的每一块至少这么大。
    public static let automaticMinimum = CGSize(width: 480, height: 260)
    /// 主动新增窗口时可以更小，仍足够显示选择列表。
    public static let compactMinimum = CGSize(width: 300, height: 180)
    /// 手动分屏和拖动间隙的下限。
    public static let manualMinimum = CGSize(width: 150, height: 90)
    /// 距内容区边缘多近时占一整列或一整行。
    public static let outerReach: CGFloat = 16
}

/// 拖动的落点。
public enum DropTarget: Equatable, Sendable {
    case edge(target: UUID, edge: Edge)
    case swap(target: UUID)
    case outer(tab: UUID, edge: Edge)
}

public struct TabLayout: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    /// 用户起的名字。为 nil 时取首个窗口的名称。
    public var name: String?
    /// 空标签页为 nil。
    public var root: LayoutNode?
    public var focused: UUID?
    public var zoomed: UUID?

    public init(id: UUID = UUID(), panel: PanelDescriptor? = nil) {
        self.id = id
        root = panel.map(LayoutNode.panel)
        focused = panel?.id
    }

    public var panels: [PanelDescriptor] { root?.panels ?? [] }
    public func contains(_ panel: UUID) -> Bool { root?.contains(panel) == true }

    /// 实际显示的内容。放大时只有一块。
    public var visible: LayoutNode? {
        zoomed.flatMap { id in panels.first { $0.id == id } }.map(LayoutNode.panel) ?? root
    }

    /// 新窗口的位置：先沿长边分当前窗口，再分最大的窗口，都放不下时为 nil。
    public func placement(in size: CGSize, minimum: CGSize = TileMetrics.automaticMinimum) -> (target: UUID, edge: Edge)? {
        guard let root else { return nil }
        func edge(_ frame: CGRect) -> Edge? {
            let gap = TileMetrics.gap
            if frame.width >= frame.height {
                return (frame.width - gap) / 2 >= minimum.width && frame.height >= minimum.height ? .right : nil
            }
            return (frame.height - gap) / 2 >= minimum.height && frame.width >= minimum.width ? .bottom : nil
        }
        let frames = root.measure(in: CGRect(origin: .zero, size: size), gap: TileMetrics.gap).panels
        if let current = frames.first(where: { $0.id == focused }), let edge = edge(current.frame) { return (current.id, edge) }
        guard let largest = frames.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              let edge = edge(largest.frame) else { return nil }
        return (largest.id, edge)
    }

    /// 新面板按钮可在常规选位失败后尝试紧凑尺寸。预告和实际插入共用。
    public func automaticPlacement(in size: CGSize, isCompact: Bool) -> (target: UUID, edge: Edge)? {
        placement(in: size) ?? (isCompact ? placement(in: size, minimum: TileMetrics.compactMinimum) : nil)
    }

    /// 指针位置对应的落点和预览范围。`size` 为内容区尺寸，原点在左上角。
    public func drop(_ panel: UUID, at point: CGPoint, in size: CGSize) -> (target: DropTarget, frame: CGRect)? {
        let area = CGRect(origin: .zero, size: size)
        guard point.x >= 0, point.y >= 0, point.x <= size.width, point.y <= size.height else { return nil }
        guard let root else { return (.outer(tab: id, edge: .left), area) }
        func nearest(_ distances: [(Edge, CGFloat)]) -> (Edge, CGFloat) { distances.min { $0.1 < $1.1 }! }
        let outer = nearest([(.left, point.x), (.right, size.width - point.x), (.top, point.y), (.bottom, size.height - point.y)])
        if outer.1 <= TileMetrics.outerReach {
            guard let rest = root.removing(panel) else { return nil }
            // 预览与结果用同一套计算。插入的占位标识必须与被拖动的窗口一致。
            let result = rest.insertingOuter(PanelDescriptor(id: panel, kind: .accounts), at: outer.0)
            let frame = result.measure(in: area, gap: TileMetrics.gap).panels.first { $0.id == panel }!.frame
            return (.outer(tab: id, edge: outer.0), frame)
        }
        let frames = (visible ?? root).measure(in: area, gap: TileMetrics.gap).panels
        guard let hit = frames.first(where: { $0.id != panel && $0.frame.contains(point) }) else { return nil }
        let frame = hit.frame, x = (point.x - frame.minX) / frame.width, y = (point.y - frame.minY) / frame.height
        if abs(x - 0.5) < 0.2, abs(y - 0.5) < 0.2 { return (.swap(target: hit.id), frame) }
        let edge = nearest([(.left, x), (.right, 1 - x), (.top, y), (.bottom, 1 - y)]).0
        var half = frame
        if edge.axis == .horizontal { half.size.width /= 2 } else { half.size.height /= 2 }
        if edge == .right { half.origin.x = frame.midX }
        if edge == .bottom { half.origin.y = frame.midY }
        return (.edge(target: hit.id, edge: edge), half)
    }

    mutating func insert(_ panel: PanelDescriptor, at edge: Edge, of target: UUID) {
        root = root?.inserting(panel, at: edge, of: target)
        focused = panel.id
        zoomed = nil
    }

    mutating func insertOuter(_ panel: PanelDescriptor, at edge: Edge) {
        root = root?.insertingOuter(panel, at: edge) ?? .panel(panel)
        focused = panel.id
        zoomed = nil
    }

    mutating func remove(_ panel: UUID) {
        let next = root?.heir(of: panel)
        root = root?.removing(panel)
        if zoomed == panel || panels.count < 2 { zoomed = nil }
        if focused == panel { focused = next ?? panels.first?.id }
    }

    mutating func replace(_ id: UUID, with panel: PanelDescriptor) {
        root = root?.mappingPanels { $0.id == id ? panel : $0 }
        if focused == id { focused = panel.id }
        zoomed = nil
    }

    /// 修复读取到的内容。标识重复或结构为空时返回 nil。
    func validated(excluding seen: Set<UUID>) -> TabLayout? {
        guard let root else { return self }
        var result = self, ids = Set<UUID>()
        // 同一标签页内重复的标识无法安全拆开，整页放弃。
        guard root.panels.allSatisfy({ ids.insert($0.id).inserted }), ids.isDisjoint(with: seen), let valid = root.normalized() else { return nil }
        result.root = valid
        if focused.map(ids.contains) != true { result.focused = valid.panels[0].id }
        if let zoomed, !ids.contains(zoomed) || ids.count == 1 { result.zoomed = nil }
        return result
    }
}

/// 一个 macOS 窗口。始终至少有一个标签页。
public struct WindowLayout: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public internal(set) var tabs: [TabLayout]
    public internal(set) var activeTab: UUID
    public internal(set) var frame: CGRect?

    public init(id: UUID = UUID(), tab: TabLayout, frame: CGRect? = nil) {
        self.id = id
        tabs = [tab]
        activeTab = tab.id
        self.frame = frame
    }

    var activeIndex: Int { tabs.firstIndex { $0.id == activeTab } ?? 0 }
    public var active: TabLayout { tabs[activeIndex] }
    public var panels: [PanelDescriptor] { tabs.flatMap(\.panels) }
}

/// 全部窗口的布局。所有结构变化都在这里完成，界面只负责呈现。
public struct WorkspaceLayout: Codable, Equatable, Sendable {
    public internal(set) var windows: [WindowLayout] = []

    public init() {}

    public var panels: [PanelDescriptor] { windows.flatMap(\.panels) }
    public func panel(_ id: UUID) -> PanelDescriptor? { panels.first { $0.id == id } }
    public func window(_ id: UUID) -> WindowLayout? { windows.first { $0.id == id } }
    public func window(containing panel: UUID) -> WindowLayout? { windows.first { $0.tabs.contains { $0.contains(panel) } } }
    public func window(ofTab tab: UUID) -> WindowLayout? { windows.first { $0.tabs.contains { $0.id == tab } } }
    public func tab(_ id: UUID) -> TabLayout? { windows.lazy.flatMap(\.tabs).first { $0.id == id } }
    public func tab(containing panel: UUID) -> TabLayout? { windows.lazy.flatMap(\.tabs).first { $0.contains(panel) } }

    // MARK: 新增

    @discardableResult
    public mutating func openWindow(_ panel: PanelDescriptor?, frame: CGRect? = nil) -> UUID {
        let window = WindowLayout(tab: TabLayout(panel: panel), frame: frame)
        windows.append(window)
        return window.id
    }

    public mutating func insert(_ panel: PanelDescriptor, at edge: Edge, of target: UUID) {
        guard self.panel(panel.id) == nil else { return }
        change(tabContaining: target) { $0.insert(panel, at: edge, of: target) }
    }

    /// 自动选位。当前标签页放不下时新建标签页。`size` 为内容区尺寸，`isCompact` 时允许分得更小。
    public mutating func place(_ panel: PanelDescriptor, in window: UUID, size: CGSize, isCompact: Bool = false) {
        guard self.panel(panel.id) == nil, let index = windows.firstIndex(where: { $0.id == window }) else { return }
        let tab = windows[index].activeIndex, active = windows[index].tabs[tab]
        if active.root == nil {
            windows[index].tabs[tab].insertOuter(panel, at: .left)
        } else if let place = active.automaticPlacement(in: size, isCompact: isCompact) {
            windows[index].tabs[tab].insert(panel, at: place.edge, of: place.target)
        } else {
            addTab(panel, in: window)
        }
    }

    // MARK: 标签页

    @discardableResult
    public mutating func addTab(_ panel: PanelDescriptor? = nil, in window: UUID) -> UUID? {
        guard let index = windows.firstIndex(where: { $0.id == window }) else { return nil }
        let tab = TabLayout(panel: panel)
        windows[index].tabs.append(tab)
        windows[index].activeTab = tab.id
        return tab.id
    }

    public mutating func activateTab(_ id: UUID) { change(windowOfTab: id) { $0.activeTab = id } }

    /// 关闭标签页及其中的全部面板。最后一个标签页关闭时窗口一并关闭。
    public mutating func closeTab(_ id: UUID) {
        guard let index = windows.firstIndex(where: { $0.tabs.contains { $0.id == id } }) else { return }
        let position = windows[index].tabs.firstIndex { $0.id == id }!
        windows[index].tabs.remove(at: position)
        if windows[index].tabs.isEmpty {
            windows.remove(at: index)
        } else if windows[index].activeTab == id {
            windows[index].activeTab = windows[index].tabs[max(0, position - 1)].id
        }
    }

    /// 空白名称恢复为默认名称。
    public mutating func renameTab(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        change(tab: id) { $0.name = name.isEmpty ? nil : String(name.prefix(80)) }
    }

    /// 移到移除自身之后的第 `position` 位。
    public mutating func moveTab(_ id: UUID, to position: Int) {
        change(windowOfTab: id) {
            let tab = $0.tabs.remove(at: $0.tabs.firstIndex { $0.id == id }!)
            $0.tabs.insert(tab, at: min(max(0, position), $0.tabs.count))
        }
    }

    // MARK: 移动与关闭

    /// 标识不变，因此会话不会重启。标签页的最后一个面板移走后，该标签页关闭。
    @discardableResult
    public mutating func move(_ panel: UUID, to drop: DropTarget) -> Bool {
        let destination: UUID? = switch drop {
        case let .edge(target, _), let .swap(target): target == panel ? nil : tab(containing: target)?.id
        case let .outer(tab, _): self.tab(tab)?.id
        }
        guard let descriptor = self.panel(panel), let destination, let source = tab(containing: panel) else { return false }
        switch drop {
        case let .swap(target):
            let other = self.panel(target)!
            if source.id == destination {
                change(tab: source.id) {
                    $0.root = $0.root?.mappingPanels { $0.id == panel ? other : $0.id == target ? descriptor : $0 }
                    $0.zoomed = nil
                }
            } else {
                change(tab: source.id) { $0.replace(panel, with: other) }
                change(tab: destination) { $0.replace(target, with: descriptor) }
            }
        case let .edge(target, edge):
            change(tab: source.id) { $0.remove(panel) }
            change(tab: destination) { $0.insert(descriptor, at: edge, of: target) }
        case let .outer(_, edge):
            guard source.id != destination || source.panels.count > 1 else { return false }
            change(tab: source.id) { $0.remove(panel) }
            change(tab: destination) { $0.insertOuter(descriptor, at: edge) }
        }
        focus(panel)
        if tab(source.id)?.root == nil { closeTab(source.id) }
        return true
    }

    /// 已经独占一个 macOS 窗口时返回 nil。
    @discardableResult
    public mutating func moveToNewWindow(_ panel: UUID, frame: CGRect? = nil) -> UUID? {
        guard let source = window(containing: panel), source.panels.count > 1 || source.tabs.count > 1,
              let descriptor = self.panel(panel) else { return nil }
        remove(panel)
        return openWindow(descriptor, frame: frame)
    }

    public mutating func remove(_ panel: UUID) {
        guard let tab = tab(containing: panel) else { return }
        change(tab: tab.id) { $0.remove(panel) }
        if tab.panels.count == 1 { closeTab(tab.id) }
    }

    // MARK: 焦点与尺寸

    public mutating func focus(_ panel: UUID) {
        guard let tab = tab(containing: panel) else { return }
        activateTab(tab.id)
        change(tab: tab.id) {
            $0.focused = panel
            if $0.zoomed != nil { $0.zoomed = panel }
        }
    }

    public mutating func toggleZoom(_ panel: UUID) {
        change(tabContaining: panel) {
            $0.focused = panel
            $0.zoomed = $0.zoomed == nil && $0.panels.count > 1 ? panel : nil
        }
    }

    public func neighbor(of panel: UUID, toward edge: Edge) -> UUID? { tab(containing: panel)?.root?.neighbor(of: panel, toward: edge) }

    /// 拖动间隙。`start` 为拖动开始时的比例，`delta` 为累计移动距离。
    public mutating func resize(_ gutter: Gutter, from start: [Double], by delta: CGFloat) {
        guard start.indices.contains(gutter.index + 1), gutter.room > 0, delta.isFinite else { return }
        let sum = start[gutter.index] + start[gutter.index + 1]
        let floor = gutter.axis == .horizontal ? TileMetrics.manualMinimum.width : TileMetrics.manualMinimum.height
        let minimum = min(sum / 2, floor / gutter.room)
        var fractions = start
        fractions[gutter.index] = min(sum - minimum, max(minimum, start[gutter.index] + delta / gutter.room))
        fractions[gutter.index + 1] = sum - fractions[gutter.index]
        setFractions(fractions, split: gutter.split)
    }

    public mutating func setFractions(_ fractions: [Double], split id: UUID) {
        guard fractions.allSatisfy({ $0.isFinite && $0 > 0 }) else { return }
        let total = fractions.reduce(0, +)
        changeSplits { if $0.id == id, $0.children.count == fractions.count { $0.fractions = fractions.map { $0 / total } } }
    }

    public mutating func equalize(split id: UUID) {
        changeSplits { split in
            if split.id == id { split.fractions = split.children.map { _ in 1 / Double(split.children.count) } }
        }
    }

    public mutating func equalize(tab id: UUID) {
        change(tab: id) {
            $0.zoomed = nil
            $0.root = $0.root?.mappingSplits { split in split.fractions = split.children.map { _ in 1 / Double(split.children.count) } }
        }
    }

    public mutating func updatePanel(_ id: UUID, kind: PanelDescriptor.Kind) {
        guard panel(id).map({ $0.kind != kind }) == true else { return }
        change(tabContaining: id) { $0.root = $0.root?.mappingPanels { $0.id == id ? PanelDescriptor(id: id, kind: kind) : $0 } }
    }

    public mutating func setFrame(_ frame: CGRect, window id: UUID) { change(window: id) { $0.frame = frame } }

    // MARK: 修复

    /// 修复读取到的布局：去除重复面板与空节点，重置失效的焦点和放大状态。
    public func validated() -> WorkspaceLayout {
        var result = WorkspaceLayout()
        var seen = Set<UUID>()
        for var window in windows where seen.insert(window.id).inserted {
            var tabs: [TabLayout] = []
            for tab in window.tabs where !seen.contains(tab.id) {
                guard let valid = tab.validated(excluding: seen) else { continue }
                seen.insert(valid.id)
                seen.formUnion(valid.panels.map(\.id))
                tabs.append(valid)
            }
            guard !tabs.isEmpty else { continue }
            window.tabs = tabs
            if !tabs.contains(where: { $0.id == window.activeTab }) { window.activeTab = tabs[0].id }
            if let frame = window.frame,
               ![frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite) || frame.width < 100 || frame.height < 100 {
                window.frame = nil
            }
            result.windows.append(window)
        }
        return result
    }

    // MARK: 内部

    private mutating func change(window id: UUID, _ body: (inout WindowLayout) -> Void) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        body(&windows[index])
    }

    private mutating func change(windowOfTab tab: UUID, _ body: (inout WindowLayout) -> Void) {
        if let window = window(ofTab: tab) { change(window: window.id, body) }
    }

    private mutating func change(tab id: UUID, _ body: (inout TabLayout) -> Void) {
        change(windowOfTab: id) { window in body(&window.tabs[window.tabs.firstIndex { $0.id == id }!]) }
    }

    private mutating func change(tabContaining panel: UUID, _ body: (inout TabLayout) -> Void) {
        if let tab = tab(containing: panel) { change(tab: tab.id, body) }
    }

    private mutating func changeSplits(_ body: (inout LayoutNode.Split) -> Void) {
        for window in windows.indices {
            for tab in windows[window].tabs.indices { windows[window].tabs[tab].root = windows[window].tabs[tab].root?.mappingSplits(body) }
        }
    }
}
