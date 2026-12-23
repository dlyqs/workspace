import AppKit
import Testing
@testable import TerminalKit
@testable import WorkbenchKit
import WorkspaceCore

/// 窗口只在内存中创建，从不显示。
@Suite(.serialized) @MainActor struct WorkbenchReconciliation {
    private func make() -> (WorkbenchController, JSONFile<WorkspaceLayout>, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ws-bench-\(UUID().uuidString)")
        let file = JSONFile<WorkspaceLayout>(url: root.appendingPathComponent("layout.json"), version: 1)
        return (controller(file), file, root)
    }

    private func controller(_ file: JSONFile<WorkspaceLayout>) -> WorkbenchController {
        WorkbenchController(file: file, showsWindows: false, makeContent: { descriptor in
            guard case let .terminal(directory) = descriptor.kind else { fatalError() }
            return TerminalPanel(directory: directory)
        }, makeSidebar: { _ in NSView() })
    }

    private func pid(_ controller: WorkbenchController, _ id: UUID) -> pid_t? {
        guard let panel = controller.content(id) as? TerminalPanel, case let .running(pid) = panel.session.state else { return nil }
        return pid
    }

    @Test func panelsKeepProcessesThroughSplitsMovesAndZoom() async throws {
        let (controller, file, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        controller.restore()
        let first = try #require(controller.focusedPanel)
        controller.split(.right)
        let second = try #require(controller.focusedPanel)
        controller.split(.bottom)
        controller.focus(toward: .left)
        #expect(controller.focusedPanel == first)
        controller.split(.bottom)
        let ids = controller.layout.panels.map(\.id)
        #expect(ids.count == 4)
        let before = ids.map { pid(controller, $0) }
        #expect(before.allSatisfy { $0 != nil } && Set(before).count == 4)
        let views = ids.map { controller.content($0)?.view }

        controller.moveToNewWindow(second)
        #expect(controller.layout.windows.count == 2)
        controller.move(first, to: .left, of: second)
        controller.toggleZoom(nil)
        controller.toggleZoom(nil)
        controller.equalizePanels(nil)
        #expect(ids.map { pid(controller, $0) } == before)
        #expect(zip(ids, views).allSatisfy { controller.content($0)?.view === $1 })
        #expect(controller.content(first)?.view.window === controller.content(second)?.view.window)

        // 关闭一个面板只结束它自己的进程。
        let others = ids.filter { $0 != first }
        controller.close(first)
        try await Task.sleep(for: .milliseconds(900))
        #expect(kill(try #require(before[ids.firstIndex(of: first)!]), 0) == -1)
        #expect(others.allSatisfy { pid(controller, $0) != nil })

        await controller.shutdown()
        #expect(others.allSatisfy { pid(controller, $0) == nil })
        guard case let .loaded(saved) = file.load() else { Issue.record("layout not saved"); return }
        #expect(saved == controller.layout)
    }

    @Test func restoresLayoutWithFreshShells() async throws {
        let (controller, file, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        controller.restore()
        controller.split(.right)
        await controller.shutdown()
        let restored = self.controller(file)
        restored.restore()
        #expect(restored.layout.panels.map(\.id) == controller.layout.panels.map(\.id))
        #expect(restored.layout.panels.allSatisfy { pid(restored, $0.id) != nil })
        await restored.shutdown()
    }

    @Test func smallPanelsCannotBeSplitFurther() async {
        let (controller, _, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        controller.restore()
        for _ in 0..<8 where controller.layout.windows.count == 1 { controller.open(.terminal(directory: nil)) }
        #expect(controller.layout.windows.count == 2)
        await controller.shutdown()
    }

    @Test func movingTheDividerUpdatesTheLayout() async throws {
        let (controller, _, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        controller.restore()
        controller.split(.right)
        let id = try #require(controller.focusedPanel)
        var view = controller.content(id)?.view
        while let current = view, !(current is SplitView) { view = current.superview }
        let split = try #require(view as? SplitView)
        split.setPosition(split.bounds.width * 0.3, ofDividerAt: 0)
        let frame = try #require(controller.layout.windows[0].root.frames().first { $0.id == id }).frame
        #expect(abs(frame.width - 0.7) < 0.02)
        await controller.shutdown()
    }

    @Test func spaceIsSharedByFractionAboveMinimums() {
        #expect(SplitView.distribute(total: 1000, fractions: [0.5, 0.5], minimums: [100, 100]) == [500, 500])
        #expect(SplitView.distribute(total: 1000, fractions: [0.01, 0.99], minimums: [100, 100]) == [100, 900])
        #expect(SplitView.distribute(total: 100, fractions: [0.5, 0.5], minimums: [100, 100]) == [50, 50])
        #expect(PanelView.edge(at: CGPoint(x: 5, y: 50), in: CGRect(x: 0, y: 0, width: 100, height: 100)) == .left)
        #expect(PanelView.edge(at: CGPoint(x: 50, y: 95), in: CGRect(x: 0, y: 0, width: 100, height: 100)) == .bottom)
    }
}
