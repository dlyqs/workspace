import Foundation
import Testing
@testable import WorkspaceCore

private func terminal() -> PanelDescriptor { PanelDescriptor(kind: .terminal(directory: nil)) }

@Suite struct LayoutTree {
    let a = terminal(), b = terminal(), c = terminal(), d = terminal()

    /// 1 → 2 → 4，形成 2×2。
    private func grid() -> WorkspaceLayout {
        var layout = WorkspaceLayout()
        layout.openWindow(a)
        layout.insert(b, at: .right, of: a.id)
        layout.insert(c, at: .bottom, of: a.id)
        layout.insert(d, at: .bottom, of: b.id)
        return layout
    }

    @Test func growsToFourPanelsAndNavigates() {
        let layout = grid()
        #expect(layout.windows[0].root.panels.map(\.id) == [a.id, c.id, b.id, d.id])
        #expect(layout.neighbor(of: a.id, toward: .right) == b.id)
        #expect(layout.neighbor(of: a.id, toward: .bottom) == c.id)
        #expect(layout.neighbor(of: d.id, toward: .left) == c.id)
        #expect(layout.neighbor(of: d.id, toward: .top) == b.id)
        #expect(layout.neighbor(of: a.id, toward: .left) == nil)
    }

    @Test func sameDirectionSplitsShareOneLevel() {
        var layout = WorkspaceLayout()
        layout.openWindow(a)
        layout.insert(b, at: .right, of: a.id)
        layout.insert(c, at: .left, of: b.id)
        guard case let .split(split) = layout.windows[0].root else { Issue.record("no split"); return }
        #expect(split.children.count == 3)
        #expect(split.fractions == [0.5, 0.25, 0.25])
        #expect(layout.windows[0].root.panels.map(\.id) == [a.id, c.id, b.id])
    }

    @Test func removalCollapsesAndMovesFocus() {
        var layout = grid()
        layout.focus(d.id)
        layout.remove(d.id)
        #expect(layout.windows[0].focused == b.id)
        layout.remove(a.id)
        layout.remove(c.id)
        #expect(layout.windows[0].root == .panel(b))
        layout.remove(b.id)
        #expect(layout.windows.isEmpty)
    }

    @Test func movesAcrossWindowsKeepingIdentity() {
        var layout = grid()
        let second = layout.moveToNewWindow(d.id)
        #expect(second != nil)
        #expect(layout.windows.count == 2)
        #expect(layout.moveToNewWindow(d.id) == nil)
        layout.move(a.id, to: .top, of: d.id)
        #expect(layout.window(containing: a.id)?.id == second)
        #expect(Set(layout.panels.map(\.id)) == Set([a, b, c, d].map(\.id)))
        // 最后一个面板移走后原窗口消失。
        layout.move(d.id, to: .left, of: b.id)
        layout.move(a.id, to: .left, of: b.id)
        #expect(layout.windows.count == 1)
        #expect(layout.panels.count == 4)
    }

    @Test func zoomAndProportions() {
        var layout = grid()
        layout.toggleZoom(a.id)
        #expect(layout.windows[0].zoomed == a.id)
        layout.focus(b.id)
        #expect(layout.windows[0].zoomed == b.id)
        layout.toggleZoom(b.id)
        #expect(layout.windows[0].zoomed == nil)
        guard case let .split(split) = layout.windows[0].root else { Issue.record("no split"); return }
        layout.setFractions([3, 1], split: split.id)
        #expect(layout.windows[0].root.frames().first { $0.id == a.id }?.frame.width == 0.75)
        layout.setFractions([.nan, 1], split: split.id)
        layout.setFractions([1, 1, 1], split: split.id)
        #expect(layout.windows[0].root.frames().first { $0.id == a.id }?.frame.width == 0.75)
        layout.equalize(window: layout.windows[0].id)
        #expect(layout.windows[0].root.frames().allSatisfy { $0.frame.width == 0.5 && $0.frame.height == 0.5 })
    }

    @Test func roundTripsAndRepairsDamage() throws {
        let layout = grid()
        let data = try JSONEncoder().encode(layout)
        #expect(try JSONDecoder().decode(WorkspaceLayout.self, from: data).validated() == layout)

        var broken = layout
        broken.openWindow(a) // 重复面板
        var window = WindowLayout(panel: terminal(), frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        window.focused = UUID()
        window.zoomed = UUID()
        window.root = .split(.init(axis: .horizontal, children: [
            window.root, .split(.init(axis: .vertical, children: [], fractions: [])),
        ], fractions: [-1]))
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(broken)) as! [String: Any]
        let extra = try JSONSerialization.jsonObject(with: JSONEncoder().encode(window))
        let merged = ["windows": (json["windows"] as! [Any]) + [extra]]
        let repaired = try JSONDecoder().decode(
            WorkspaceLayout.self, from: JSONSerialization.data(withJSONObject: merged)).validated()
        #expect(repaired.windows.count == 2)
        #expect(repaired.windows[1].root.panels.count == 1)
        #expect(repaired.windows[1].focused == repaired.windows[1].root.panels[0].id)
        #expect(repaired.windows[1].zoomed == nil)
        #expect(repaired.windows[1].frame == nil)
    }
}
