import CoreGraphics
import Foundation
import Testing
@testable import WorkspaceCore

private func terminal() -> PanelDescriptor { PanelDescriptor(kind: .terminal(directory: nil)) }
private let area = CGSize(width: 1200, height: 700)

/// 检查布局的全部不变量。
private func check(_ layout: WorkspaceLayout, _ expected: Set<UUID>) -> Bool {
    let ids = layout.panels.map(\.id)
    guard ids.count == expected.count, Set(ids) == expected else { return false }
    func valid(_ node: LayoutNode) -> Bool {
        guard case let .split(split) = node else { return true }
        return split.children.count > 1 && split.children.count == split.fractions.count
            && split.fractions.allSatisfy { $0 > 0 && $0.isFinite } && abs(split.fractions.reduce(0, +) - 1) < 1e-6
            && split.children.allSatisfy { if case let .split(inner) = $0 { inner.axis != split.axis && valid($0) } else { true } }
    }
    return layout.windows.allSatisfy { window in
        window.tabs.contains { $0.id == window.activeTab } && window.tabs.allSatisfy { tab in
            guard let root = tab.root else { return tab.focused == nil && tab.zoomed == nil }
            return valid(root) && tab.focused.map(root.contains) == true && tab.zoomed.map(root.contains) != false
        }
    }
}

@Suite struct Tiling {
    let a = terminal(), b = terminal(), c = terminal(), d = terminal()

    private func row(_ panels: [PanelDescriptor]) -> WorkspaceLayout {
        var layout = WorkspaceLayout()
        layout.openWindow(panels[0])
        for (previous, next) in zip(panels, panels.dropFirst()) { layout.insert(next, at: .right, of: previous.id) }
        layout.equalize(tab: layout.windows[0].activeTab)
        return layout
    }

    private func frame(_ layout: WorkspaceLayout, _ panel: PanelDescriptor) -> CGRect {
        layout.tab(containing: panel.id)!.root!.measure(in: CGRect(origin: .zero, size: area), gap: TileMetrics.gap).panels.first { $0.id == panel.id }!.frame
    }

    @Test func automaticPlacementFollowsTheLongSide() {
        var layout = WorkspaceLayout()
        let window = layout.openWindow(a)
        #expect(layout.windows[0].active.placement(in: area)! == (a.id, .right))
        #expect(layout.windows[0].active.placement(in: CGSize(width: 600, height: 900))! == (a.id, .bottom))
        #expect(layout.windows[0].active.placement(in: CGSize(width: 900, height: 600)) == nil)
        // 连续新增：四块之后放不下，新建标签页。
        [b, c, d, terminal()].forEach { layout.place($0, in: window, size: area) }
        #expect(layout.windows.count == 1 && layout.windows[0].tabs.map(\.panels.count) == [4, 1])
        #expect(layout.windows[0].activeTab == layout.windows[0].tabs[1].id)
        // 空标签页直接填入。
        layout.addTab(in: window)
        let filling = terminal()
        layout.place(filling, in: window, size: .zero)
        #expect(layout.windows[0].tabs.count == 3 && layout.windows[0].active.root == .panel(filling))
    }

    @Test func outerInsertionSharesEvenly() {
        var layout = row([a, b])
        let tab = layout.windows[0].activeTab
        layout.addTab(c, in: layout.windows[0].id)
        let done1 = layout.move(c.id, to: .outer(tab: tab, edge: .left))
        #expect(done1)
        #expect(layout.panels.map(\.id) == [c.id, a.id, b.id] && layout.windows[0].tabs.count == 1)
        #expect([a, b, c].allSatisfy { abs(frame(layout, $0).width - (area.width - 12) / 3) < 0.01 })
        let done2 = layout.move(c.id, to: .outer(tab: tab, edge: .bottom))
        #expect(done2)
        #expect(frame(layout, c).width == area.width && frame(layout, c).height == 347)
        // 独占标签页时没有可移动的位置。
        var single = row([a])
        let done3 = single.move(a.id, to: .outer(tab: single.windows[0].activeTab, edge: .left))
        #expect(!done3)
    }

    @Test func closingGivesSpaceToTheNeighbour() {
        var layout = row([a, b, c, d])
        let before = [a, b, c, d].map { frame(layout, $0) }
        layout.focus(c.id)
        layout.remove(c.id)
        #expect(layout.windows[0].active.focused == b.id)
        // 归前一个相邻窗口，其余几乎不变，仅间隙减少一处。
        #expect(abs(frame(layout, a).width - before[0].width) < 3 && abs(frame(layout, d).width - before[3].width) < 3)
        #expect(frame(layout, b).width > before[1].width * 1.9)
        layout.focus(a.id)
        layout.remove(a.id)
        #expect(layout.windows[0].active.focused == b.id)
    }

    @Test func swapsKeepEveryOtherFrame() {
        var layout = row([a, b])
        layout.insert(c, at: .bottom, of: b.id)
        let before = [a, b, c].map { frame(layout, $0) }
        let done4 = layout.move(a.id, to: .swap(target: c.id))
        #expect(done4)
        #expect([c, b, a].map { frame(layout, $0) } == before && layout.windows[0].active.focused == a.id)
        let done5 = layout.move(a.id, to: .swap(target: a.id))
        let done6 = layout.move(a.id, to: .swap(target: UUID()))
        #expect(!done5 && !done6)
        // 跨 macOS 窗口互换。
        let other = layout.openWindow(d)
        let done7 = layout.move(a.id, to: .swap(target: d.id))
        #expect(done7)
        #expect(layout.window(containing: a.id)?.id == other && layout.window(containing: d.id)?.id == layout.windows[0].id)
        #expect(check(layout, Set([a, b, c, d].map(\.id))))
    }

    @Test func dropPreviewMatchesTheResult() throws {
        let layout = row([a, b, c])
        let tab = layout.windows[0].active
        for x in stride(from: CGFloat(1), to: area.width, by: 37) {
            for y in stride(from: CGFloat(1), to: area.height, by: 41) {
                guard let drop = tab.drop(a.id, at: CGPoint(x: x, y: y), in: area) else { continue }
                guard case .outer = drop.target else { continue }
                var moved = layout
                let done8 = moved.move(a.id, to: drop.target)
                #expect(done8)
                let result = frame(moved, a)
                #expect(abs(result.minX - drop.frame.minX) < 0.01 && abs(result.width - drop.frame.width) < 0.01 && abs(result.height - drop.frame.height) < 0.01)
            }
        }
        #expect(tab.drop(a.id, at: CGPoint(x: 200, y: 300), in: area) == nil, "不能放在自己上")
        #expect(tab.drop(a.id, at: CGPoint(x: -1, y: 300), in: area) == nil)
        let empty = try #require(TabLayout().drop(a.id, at: CGPoint(x: 600, y: 300), in: area))
        #expect(empty.frame.size == area)
        // 放大时只有显示中的一块可作为目标。
        var zoomed = tab
        zoomed.zoomed = b.id
        #expect(zoomed.drop(a.id, at: CGPoint(x: 600, y: 350), in: area)?.target == .swap(target: b.id))
    }

    @Test func tabsCanBeNamedSortedAndClosed() {
        var layout = row([a])
        let window = layout.windows[0].id, first = layout.windows[0].activeTab
        let second = layout.addTab(b, in: window)!, third = layout.addTab(c, in: window)!
        layout.moveTab(third, to: 0)
        #expect(layout.windows[0].tabs.map(\.id) == [third, first, second] && layout.windows[0].activeTab == third)
        layout.moveTab(third, to: 99)
        #expect(layout.windows[0].tabs.map(\.id) == [first, second, third])
        layout.renameTab(second, to: "服务")
        layout.renameTab(second, to: "  ")
        #expect(layout.tab(second)?.name == nil)
        layout.closeTab(third)
        #expect(layout.windows[0].activeTab == second)
        layout.closeTab(first)
        #expect(layout.windows[0].activeTab == second && layout.panels.map(\.id) == [b.id])
        layout.remove(b.id)
        #expect(layout.windows.isEmpty)
    }

    @Test func randomOperationsNeverLosePanels() {
        var generator = SplitMix(state: 7)
        for _ in 0..<20 {
            var layout = WorkspaceLayout(), alive = Set<UUID>()
            let size = CGSize(width: .random(in: 400...2000, using: &generator), height: .random(in: 300...1200, using: &generator))
            var failure: String?
            for step in 0..<2000 where failure == nil {
                let before = layout, all = layout.panels.map(\.id), tabs = layout.windows.flatMap(\.tabs)
                func pick() -> UUID { all.randomElement(using: &generator)! }
                let edge = Edge.allCases.randomElement(using: &generator)!, kind = Int.random(in: 0..<12, using: &generator)
                if all.isEmpty || kind < 2 {
                    let panel = terminal()
                    if let window = layout.windows.randomElement(using: &generator)?.id { layout.place(panel, in: window, size: size) } else { layout.openWindow(panel) }
                    alive.insert(panel.id)
                } else {
                    switch kind {
                    case 2: layout.move(pick(), to: .swap(target: pick()))
                    case 3: layout.move(pick(), to: .edge(target: pick(), edge: edge))
                    case 4: layout.move(pick(), to: .outer(tab: tabs.randomElement(using: &generator)!.id, edge: edge))
                    case 5:
                        let point = CGPoint(x: .random(in: 0...size.width, using: &generator), y: .random(in: 0...size.height, using: &generator)), id = pick()
                        if let drop = tabs.randomElement(using: &generator)!.drop(id, at: point, in: size) { layout.move(id, to: drop.target) }
                    case 6: layout.toggleZoom(pick())
                    case 7: layout.activateTab(tabs.randomElement(using: &generator)!.id)
                    case 8: layout.moveToNewWindow(pick())
                    case 9: layout.moveTab(tabs.randomElement(using: &generator)!.id, to: .random(in: 0..<5, using: &generator))
                    case 10: layout.addTab(in: layout.windows.randomElement(using: &generator)!.id)
                    default: let id = pick(); layout.remove(id); alive.remove(id)
                    }
                }
                if !check(layout, alive) { failure = "第 \(step) 步，操作 \(kind)：\(before) → \(layout)" }
            }
            #expect(failure == nil, "\(failure ?? "")")
            let isStable = layout.validated() == layout
            #expect(isStable)
        }
    }
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// 与用户确认过的界面稿逐步比对。样本由 `docs/prototypes/layout-cases.mjs` 生成。
@Suite struct PrototypeParity {
    /// 界面稿中的标识与面板标识一一对应。
    private struct Names {
        var ids: [String: UUID] = [:], names: [UUID: String] = [:]
        mutating func panel(_ name: String) -> PanelDescriptor {
            let panel = PanelDescriptor(kind: .terminal(directory: nil))
            ids[name] = panel.id
            names[panel.id] = name
            return panel
        }
    }

    private func near(_ a: Double, _ b: Double, _ tolerance: Double = 1e-5) -> Bool { abs(a - b) <= tolerance }

    private func matches(_ node: LayoutNode?, _ expected: Any, _ names: Names) -> Bool {
        switch node {
        case nil: return expected is NSNull
        case let .panel(panel): return names.names[panel.id] == expected as? String
        case let .split(split):
            guard let list = expected as? [Any], let axis = list[0] as? String, let fractions = list[1] as? [Double], let children = list[2] as? [Any] else { return false }
            return axis == (split.axis == .horizontal ? "h" : "v") && fractions.count == split.fractions.count && children.count == split.children.count
                && zip(fractions, split.fractions).allSatisfy { near($0, $1) } && zip(split.children, children).allSatisfy { matches($0, $1, names) }
        }
    }

    private func matches(_ window: WindowLayout, _ expected: [String: Any], _ names: Names) -> Bool {
        let tabs = expected["tabs"] as! [[Any]]
        return tabs.count == window.tabs.count && window.activeIndex == expected["active"] as? Int && zip(window.tabs, tabs).allSatisfy { tab, value in
            matches(tab.root, value[0], names) && tab.focused.flatMap { names.names[$0] } == value[1] as? String
                // 界面稿在只剩一块时仍保留放大标记，显示效果相同。
                && tab.zoomed.flatMap { names.names[$0] } == (tab.panels.count > 1 ? value[2] as? String : nil)
        }
    }

    private func split(_ tab: TabLayout, _ name: [String], _ names: Names) -> LayoutNode.Split? {
        func search(_ node: LayoutNode?) -> LayoutNode.Split? {
            guard case let .split(split)? = node else { return nil }
            let ids = node!.panels.map(\.id)
            if names.names[ids.first!] == name[0], names.names[ids.last!] == name[1], (split.axis == .horizontal ? "h" : "v") == name[2] { return split }
            return split.children.lazy.compactMap(search).first
        }
        return search(tab.root)
    }

    @Test func everyStepMatchesTheApprovedPrototype() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/layout-cases.json")
        let rounds = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        var count = 0
        for (round, value) in rounds.enumerated() {
            let start = value["start"] as! [String: Any], size = start["size"] as! [Double], area = CGSize(width: size[0], height: size[1])
            var names = Names(), layout = WorkspaceLayout()
            layout.openWindow(names.panel((start["tabs"] as! [[Any]])[0][0] as! String))
            for (index, item) in (value["steps"] as! [[Any]]).enumerated() {
                let step = item[0] as! [Any], place = "第 \(round) 轮第 \(index) 步 \(step)"
                let window = layout.windows[0].id, tabs = layout.windows[0].tabs
                func id(_ position: Int) -> UUID { names.ids[step[position] as! String]! }
                func edge(_ position: Int) -> Edge { Edge(rawValue: step[position] as! String)! }
                switch step[0] as! String {
                case "open":
                    let panel = names.panel(step[1] as! String)
                    if step[2] as! Bool, layout.windows[0].active.root != nil { layout.addTab(panel, in: window) } else { layout.place(panel, in: window, size: area) }
                case "swap":
                    let done9 = layout.move(id(1), to: .swap(target: id(2)))
                    #expect(done9 == step[3] as! Bool, "\(place)")
                case "edge":
                    let done10 = layout.move(id(1), to: .edge(target: id(2), edge: edge(3)))
                    #expect(done10 == step[4] as! Bool, "\(place)")
                case "outer":
                    let done11 = layout.move(id(1), to: .outer(tab: tabs[step[2] as! Int].id, edge: edge(3)))
                    #expect(done11 == step[4] as! Bool, "\(place)")
                case "drop":
                    let found = layout.windows[0].active.drop(id(1), at: CGPoint(x: step[2] as! Double, y: step[3] as! Double), in: area)
                    guard let expected = step[4] as? [Any] else { #expect(found == nil, "\(place)"); break }
                    let drop = try #require(found, "\(place)"), box = expected[3] as! [Double]
                    #expect(zip([drop.frame.minX, drop.frame.minY, drop.frame.width, drop.frame.height], box).allSatisfy { near($0, $1, 1e-3) }, "\(place)")
                    let kind: String = switch drop.target {
                    case .edge: "edge"
                    case .swap: "swap"
                    case .outer: "outer"
                    }
                    #expect(kind == expected[0] as! String, "\(place)")
                    layout.move(id(1), to: drop.target)
                case "zoom": layout.toggleZoom(id(1))
                case "tab": layout.activateTab(tabs[step[1] as! Int].id)
                case "close":
                    layout.remove(id(1))
                    // 界面稿只有一个 macOS 窗口，最后一个标签页关闭后以空标签页代替。
                    if layout.windows.isEmpty { layout.openWindow(nil) }
                case "go":
                    layout.setFocus(id(1))
                    if let next = layout.neighbor(of: id(1), toward: edge(2)) { layout.focus(next) }
                case "resize":
                    let split = try #require(split(layout.windows[0].active, step[1] as! [String], names), "\(place)")
                    let gutters = layout.windows[0].active.root!.measure(in: CGRect(origin: .zero, size: area), gap: TileMetrics.gap).gutters
                    let gutter = try #require(gutters.first { $0.split == split.id && $0.index == step[2] as! Int })
                    layout.resize(gutter, from: split.fractions, by: step[3] as! Double)
                case "equal": layout.equalize(split: try #require(split(layout.windows[0].active, step[1] as! [String], names), "\(place)").id)
                case "sort": layout.moveTab(tabs[step[1] as! Int].id, to: step[2] as! Int)
                default: Issue.record("未知操作 \(place)")
                }
                try #require(matches(layout.windows[0], item[1] as! [String: Any], names), "\(place)")
                count += 1
            }
        }
        #expect(count > 900)
    }
}

private extension WorkspaceLayout {
    /// 界面稿的“聚焦”不改变放大状态。
    mutating func setFocus(_ panel: UUID) {
        let zoomed = tab(containing: panel)?.zoomed
        focus(panel)
        guard let window = windows.firstIndex(where: { $0.tabs.contains { $0.contains(panel) } }),
              let tab = windows[window].tabs.firstIndex(where: { $0.contains(panel) }) else { return }
        windows[window].tabs[tab].zoomed = zoomed
    }
}
