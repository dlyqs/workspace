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

    private func root(_ layout: WorkspaceLayout) -> LayoutNode { layout.windows[0].active.root! }

    @Test func growsToFourPanelsAndNavigates() {
        let layout = grid()
        #expect(layout.panels.map(\.id) == [a.id, c.id, b.id, d.id])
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
        guard case let .split(split) = root(layout) else { Issue.record("no split"); return }
        #expect(split.children.count == 3)
        #expect(split.fractions == [0.5, 0.25, 0.25])
        #expect(layout.panels.map(\.id) == [a.id, c.id, b.id])
    }

    @Test func removalCollapsesAndMovesFocus() {
        var layout = grid()
        layout.focus(d.id)
        layout.remove(d.id)
        #expect(layout.windows[0].active.focused == b.id)
        layout.remove(a.id)
        layout.remove(c.id)
        #expect(root(layout) == .panel(b))
        layout.remove(b.id)
        #expect(layout.windows.isEmpty)
    }

    @Test func movesAcrossWindowsKeepingIdentity() {
        var layout = grid()
        let second = layout.moveToNewWindow(d.id)
        #expect(second != nil)
        #expect(layout.windows.count == 2)
        #expect(layout.moveToNewWindow(d.id) == nil)
        layout.move(a.id, to: .edge(target: d.id, edge: .top))
        #expect(layout.window(containing: a.id)?.id == second)
        #expect(Set(layout.panels.map(\.id)) == Set([a, b, c, d].map(\.id)))
        // 最后一个面板移走后原窗口消失。
        layout.move(d.id, to: .edge(target: b.id, edge: .left))
        layout.move(a.id, to: .edge(target: b.id, edge: .left))
        #expect(layout.windows.count == 1)
        #expect(layout.panels.count == 4)
    }

    @Test func zoomAndProportions() {
        var layout = grid()
        layout.toggleZoom(a.id)
        #expect(layout.windows[0].active.zoomed == a.id && layout.windows[0].active.visible == .panel(a))
        layout.focus(b.id)
        #expect(layout.windows[0].active.zoomed == b.id)
        layout.toggleZoom(b.id)
        #expect(layout.windows[0].active.zoomed == nil)
        guard case let .split(split) = root(layout) else { Issue.record("no split"); return }
        layout.setFractions([3, 1], split: split.id)
        #expect(root(layout).frames().first { $0.id == a.id }?.frame.width == 0.75)
        layout.setFractions([.nan, 1], split: split.id)
        layout.setFractions([1, 1, 1], split: split.id)
        #expect(root(layout).frames().first { $0.id == a.id }?.frame.width == 0.75)
        layout.equalize(tab: layout.windows[0].activeTab)
        #expect(root(layout).frames().allSatisfy { $0.frame.width == 0.5 && $0.frame.height == 0.5 })
    }

    @Test func roundTripsAndRepairsDamage() throws {
        var layout = grid()
        layout.openWindow(PanelDescriptor(kind: .project(ProjectPane(path: "/p", view: .git, isPinned: true, section: .log, file: "/p/a", directory: "/p/b"))))
        layout.addTab(in: layout.windows[1].id)
        layout.renameTab(layout.windows[1].activeTab, to: " 空白页 ")
        let data = try JSONEncoder().encode(layout)
        #expect(try JSONDecoder().decode(WorkspaceLayout.self, from: data).validated() == layout)
        #expect(layout.windows[1].active.name == "空白页")

        var broken = grid()
        broken.openWindow(a) // 重复面板
        var tab = TabLayout(panel: terminal())
        tab.focused = UUID()
        tab.zoomed = UUID()
        tab.root = .split(.init(axis: .horizontal, children: [tab.root!, .split(.init(axis: .vertical, children: [], fractions: []))], fractions: [-1]))
        var window = WindowLayout(tab: tab, frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        window.tabs.append(TabLayout(panel: b)) // 跨窗口重复
        window.activeTab = UUID()
        broken.windows.append(window)
        let repaired = try JSONDecoder().decode(WorkspaceLayout.self, from: JSONEncoder().encode(broken)).validated()
        #expect(repaired.windows.count == 2)
        #expect(repaired.windows[1].tabs.count == 1 && repaired.windows[1].activeTab == tab.id)
        let fixed = repaired.windows[1].active
        #expect(fixed.panels.count == 1 && fixed.focused == fixed.panels[0].id && fixed.zoomed == nil)
        #expect(repaired.windows[1].frame == nil)
    }
}

/// 第 1 版布局文件的转换。样本与旧版写出的结构一致。
@Suite struct LayoutMigration {
    private static let sample = """
    {"version":1,"value":{"windows":[
     {"focused":"00000000-0000-0000-0000-00000000000B","frame":[[10,20],[900,600]],"id":"00000000-0000-0000-0000-000000000001","project":"/p","sidebarCollapsed":true,
      "root":{"split":{"_0":{"axis":"horizontal","fractions":[0.25,0.75],"id":"00000000-0000-0000-0000-0000000000A0","children":[
       {"panel":{"_0":{"id":"00000000-0000-0000-0000-00000000000A","kind":{"terminal":{"directory":"/tmp"}}}}},
       {"split":{"_0":{"axis":"vertical","fractions":[0.5,0.5],"id":"00000000-0000-0000-0000-0000000000A1","children":[
        {"panel":{"_0":{"id":"00000000-0000-0000-0000-00000000000B","kind":{"git":{"project":"/p"}}}}},
        {"panel":{"_0":{"id":"00000000-0000-0000-0000-00000000000C","kind":{"changes":{"project":"/p"}}}}}]}}}]}}}},
     {"focused":"00000000-0000-0000-0000-00000000000D","frame":[[30,40],[1000,700]],"id":"00000000-0000-0000-0000-000000000002","sidebarCollapsed":false,"zoomed":"00000000-0000-0000-0000-00000000000D",
      "root":{"split":{"_0":{"axis":"vertical","fractions":[0.4,0.6],"id":"00000000-0000-0000-0000-0000000000A2","children":[
       {"panel":{"_0":{"id":"00000000-0000-0000-0000-00000000000D","kind":{"file":{"path":"/p/a.md","project":"/p"}}}}},
       {"split":{"_0":{"axis":"horizontal","fractions":[0.5,0.5],"id":"00000000-0000-0000-0000-0000000000A3","children":[
        {"panel":{"_0":{"id":"00000000-0000-0000-0000-00000000000E","kind":{"ssh":{"profileID":"00000000-0000-0000-0000-0000000000FF"}}}}},
        {"panel":{"_0":{"id":"00000000-0000-0000-0000-00000000000F","kind":{"accounts":{}}}}}]}}}]}}}}]}}
    """

    private func withDirectory(_ body: (URL, LayoutStore) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ws-layout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root, LayoutStore(paths: AppPaths(root: root)))
    }

    @Test func everyOldPanelIsConvertedAndTheOldFileIsKept() throws {
        try withDirectory { root, store in
            let old = root.appendingPathComponent("layout.json"), data = Data(Self.sample.utf8)
            try data.write(to: old)
            var layout = try #require(store.load())
            #expect(layout.windows.count == 1 && layout.windows[0].tabs.count == 2)
            // 旧版的当前窗口是最后一个。
            #expect(layout.windows[0].activeTab.uuidString.hasSuffix("0002") && layout.windows[0].frame == CGRect(x: 30, y: 40, width: 1000, height: 700))
            #expect(layout.panels.map(\.kind) == [
                .terminal(directory: "/tmp"),
                .project(ProjectPane(path: "/p", view: .git, section: .log)),
                .project(ProjectPane(path: "/p", view: .git, section: .changes)),
                .project(ProjectPane(path: "/p", view: .files, file: "/p/a.md")),
                .ssh(profileID: UUID(uuidString: "00000000-0000-0000-0000-0000000000FF")!), .accounts,
            ])
            let first = layout.windows[0].tabs[0]
            #expect(first.focused == first.panels[1].id && first.zoomed == nil)
            #expect(first.root?.frames()[0].frame.width == 0.25)
            #expect(layout.windows[0].tabs[1].zoomed == layout.windows[0].tabs[1].panels[0].id)

            // 写入新文件后不再读取旧文件，旧文件始终不变。
            layout.remove(first.panels[0].id)
            try store.save(layout)
            #expect(store.load() == layout)
            #expect(try Data(contentsOf: old) == data)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["layout-v2.json", "layout.json"])
        }
    }

    @Test func damagedFilesDoNotBlockLaunch() throws {
        for text in ["", "{}", "不是 JSON", #"{"version":1,"value":{"windows":[]}}"#, #"{"version":7,"value":{"windows":[]}}"#, String(Self.sample.dropLast(40))] {
            try withDirectory { root, store in
                let old = root.appendingPathComponent("layout.json"), data = Data(text.utf8)
                try data.write(to: old)
                #expect(store.load() == nil)
                #expect(try Data(contentsOf: old) == data)
            }
        }
        // 新文件损坏时改名保留，也不退回到过时的旧布局。
        try withDirectory { root, store in
            try Data(Self.sample.utf8).write(to: root.appendingPathComponent("layout.json"))
            try Data("坏".utf8).write(to: root.appendingPathComponent("layout-v2.json"))
            #expect(store.load() == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix("layout-v2.damaged-") })
        }
    }
}

@Suite struct ProjectRegionCompatibility {
    /// ab93c6c 的 ProjectPane 只有以下六个字段，由编译器合成 Codable。
    private struct OldPane: Codable, Equatable {
        var path: String
        var view: ProjectView
        var isPinned: Bool
        var section: GitSection
        var file: String?
        var directory: String?
    }

    @Test func oldAndNewV2CanReadEachOther() throws {
        let old = OldPane(path: "/p", view: .git, isPinned: false, section: .log, file: "/p/x", directory: "/p/bin")
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        var pane = try decoder.decode(ProjectPane.self, from: encoder.encode(old))
        #expect(pane.arrangement == .single && pane.lastContent == nil)
        for mode in ProjectArrangement.allCases {
            pane.arrangement = mode
            pane.previousRegion = .terminal
            pane.lastContent = .git
            pane.terminalFraction = 0.42
            let encoded = try encoder.encode(pane)
            #expect(try decoder.decode(OldPane.self, from: encoded) == old)
            #expect(try decoder.decode(ProjectPane.self, from: encoded) == pane)
        }
        var fields = try #require(JSONSerialization.jsonObject(with: encoder.encode(pane)) as? [String: Any])
        fields["arrangementName"] = "future"
        fields["terminalFraction"] = "invalid"
        fields["previousRegion"] = "unknown"
        let future = try decoder.decode(ProjectPane.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(future.terminalFraction == nil && future.previousRegion == nil)
        #expect(future.arrangement == .single && future.view == .git && future.file == old.file)
        #expect(ProjectArrangement.terminalFraction(-1) == 0.18)
        #expect(ProjectArrangement.terminalFraction(2) == 0.75)
        #expect(ProjectArrangement.terminalFraction(.nan) == 1.0 / 3)
        pane.isPinned = true
        #expect(pane.arrangement == .single)
    }
}
