import AppKit
import Testing
@testable import TerminalKit
@testable import WorkbenchKit
import WorkspaceCore

/// 窗口只在内存中创建，从不显示。
@Suite(.serialized) @MainActor struct WorkbenchReconciliation {
    private func make() -> (WorkbenchController, LayoutStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ws-bench-\(UUID().uuidString)")
        let store = LayoutStore(url: root.appendingPathComponent("layout-v2.json"))
        return (controller(store), store, root)
    }

    private func controller(_ store: LayoutStore) -> WorkbenchController {
        WorkbenchController(store: store, showsWindows: false, makeContent: { descriptor in
            guard case let .terminal(directory) = descriptor.kind else { fatalError() }
            return TerminalPanel(directory: directory)
        })
    }

    private func pid(_ controller: WorkbenchController, _ id: UUID) -> pid_t? {
        guard let panel = controller.content(id) as? TerminalPanel, case let .running(pid) = panel.session.state else { return nil }
        return pid
    }

    private func panelView(_ controller: WorkbenchController, _ id: UUID) -> PanelView? {
        var view = controller.content(id)?.view
        while let current = view, !(current is PanelView) { view = current.superview }
        return view as? PanelView
    }

    @Test func longConfirmationKeepsAllTargetsAboveTheButtons() throws {
        let title = "关闭“" + String(repeating: "合成项目名称", count: 20) + "”？"
        let detail = (1...40).map { "测试面板 \($0)" }.joined(separator: "\n")
        let alert = NSAlert.confirming(title, detail: detail, action: "关闭")
        let scroll = try #require(alert.accessoryView as? NSScrollView)
        let text = try #require(scroll.documentView as? NSTextView)
        #expect(text.string == title + "\n" + detail && !text.isEditable)
        #expect(scroll.hasVerticalScroller && scroll.frame.height <= 150)
        #expect(alert.buttons.map(\.title) == ["取消", "关闭"] && alert.buttons[1].hasDestructiveAction)
        #expect(alert.buttons[1].keyEquivalent.isEmpty)
    }

    @Test func panelsKeepProcessesThroughSplitsMovesAndZoom() async throws {
        let (controller, store, root) = make()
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
        controller.move(first, to: .edge(target: second, edge: .left))
        controller.toggleZoom(nil)
        controller.toggleZoom(nil)
        controller.equalizePanels(nil)
        #expect(ids.map { pid(controller, $0) } == before)
        #expect(zip(ids, views).allSatisfy { controller.content($0)?.view === $1 })
        #expect(controller.content(first)?.view.window === controller.content(second)?.view.window)

        // 关闭一个面板只结束它自己的进程。
        let others = ids.filter { $0 != first }
        controller.close(first)
        let closed = try #require(before[ids.firstIndex(of: first)!]), deadline = ContinuousClock.now + .seconds(10)
        // 系统繁忙时回收会变慢，以进程确实消失为准，不按固定时长判断。
        while kill(closed, 0) == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(kill(closed, 0) == -1)
        #expect(others.allSatisfy { pid(controller, $0) != nil })

        await controller.shutdown()
        #expect(others.allSatisfy { pid(controller, $0) == nil })
        #expect(store.load() == controller.layout)
    }

    @Test func restoresLayoutWithFreshShells() async throws {
        let (controller, store, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        controller.restore()
        controller.split(.right)
        await controller.shutdown()
        let restored = self.controller(store)
        restored.restore()
        #expect(restored.layout.panels.map(\.id) == controller.layout.panels.map(\.id))
        #expect(restored.layout.panels.allSatisfy { pid(restored, $0.id) != nil })
        await restored.shutdown()
    }

    /// 标题栏和工具栏盖在内容之上，面板必须从可用范围的顶部开始。
    @Test func panelsStayBelowTheToolbar() async throws {
        let (controller, _, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        controller.restore()
        controller.split(.bottom)
        let window = try #require(controller.window(controller.layout.windows[0].id))
        let ids = controller.layout.panels.map(\.id)
        func check(_ name: String, _ id: UUID) throws {
            window.layoutIfNeeded()
            let panel = try #require(panelView(controller, id)), frame = panel.convert(panel.bounds, to: nil)
            let available = window.contentLayoutRect
            #expect(available.height < window.contentView!.frame.height, "\(name)：测试窗口应有工具栏")
            #expect(frame.maxY <= available.maxY + 0.5 && frame.maxY > available.maxY - 20, "\(name)：\(frame) \(available)")
            #expect(frame.minY >= available.minY && frame.maxX <= available.maxX + 0.5, "\(name)")
            let header = panel.header.convert(panel.header.bounds, to: nil)
            #expect(header.maxY <= available.maxY + 0.5 && header.height == PanelHeader.height, "\(name)")
        }
        try check("普通", ids[0])
        window.setContentSize(window.contentMinSize)
        try check("最小", ids[0])
        window.setContentSize(NSSize(width: 1900, height: 1100))
        try check("放大窗口", ids[0])
        controller.focus(toward: .top)
        controller.toggleZoom(nil)
        try check("放大面板", ids[0])
        #expect(panelView(controller, ids[1])?.isHidden == true)
        window.toolbar?.isVisible = false
        window.layoutIfNeeded()
        let panel = try #require(panelView(controller, ids[0]))
        #expect(panel.convert(panel.bounds, to: nil).maxY <= window.contentLayoutRect.maxY + 0.5)
        // 系统会把可见性同步给所有同名工具栏，必须在让出执行前恢复，否则会影响并行的测试。
        window.toolbar?.isVisible = true
        await controller.shutdown()
    }

    /// 点按内容中的控件不会改变第一响应者，此时仍要把焦点移到该面板。
    @Test func focusFollowsClicksAndLeavesHiddenPanels() async throws {
        let (controller, _, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        controller.restore()
        let first = try #require(controller.focusedPanel)
        controller.split(.right)
        let second = try #require(controller.focusedPanel)
        let window = try #require(controller.window(controller.layout.windows[0].id))
        #expect((window.firstResponder as? NSView)?.isDescendant(of: controller.content(second)!.view) == true)
        controller.focusChanged(first)
        #expect((window.firstResponder as? NSView)?.isDescendant(of: controller.content(first)!.view) == true)
        controller.toggleZoom(nil)
        controller.focus(toward: .right)
        #expect(controller.focusedPanel == second && panelView(controller, first)?.isHidden == true)
        #expect((window.firstResponder as? NSView)?.isDescendant(of: controller.content(second)!.view) == true)
        await controller.shutdown()
    }

    @Test func draggingTheGapUpdatesTheLayout() async throws {
        let (controller, _, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        controller.restore()
        controller.split(.right)
        let ids = controller.layout.panels.map(\.id), left = try #require(panelView(controller, ids[0]))
        let tiles = try #require(left.superview as? TileView)
        tiles.window?.layoutIfNeeded()
        let start = CGPoint(x: left.frame.maxX + 3, y: left.frame.midY), width = left.frame.width
        tiles.beginResize(at: start, clicks: 1)
        tiles.continueResize(to: CGPoint(x: start.x - 100, y: start.y))
        #expect(abs(left.frame.width - (width - 100)) <= 1)
        // 累计位移以按下的位置为准，拖过头再拖回不会漂移。
        tiles.continueResize(to: CGPoint(x: -5000, y: start.y))
        #expect(abs(left.frame.width - TileMetrics.manualMinimum.width) <= 1)
        tiles.continueResize(to: start)
        #expect(abs(left.frame.width - width) <= 1)
        tiles.continueResize(to: CGPoint(x: start.x + 80, y: start.y))
        tiles.beginResize(at: CGPoint(x: left.frame.maxX + 3, y: start.y), clicks: 2)
        #expect(controller.layout.windows[0].active.root!.frames().allSatisfy { $0.frame.width == 0.5 })
        await controller.shutdown()
    }

    /// 全屏程序在反复隐藏、缩放和移动后，尺寸与内容仍正确。
    @Test func fullScreenProgramsSurviveHidingAndResizing() async throws {
        let (controller, _, root) = make()
        defer { try? FileManager.default.removeItem(at: root) }
        controller.restore()
        let id = try #require(controller.focusedPanel), panel = try #require(controller.content(id) as? TerminalPanel)
        let script = "draw() { printf '\\033[2J\\033[H'; stty size; printf 'END'; }; printf '\\033[?1049h'; trap draw WINCH; draw; while :; do sleep 0.05; done"
        panel.session.send("exec /bin/sh -c \"\(script.replacing("\\", with: "\\\\").replacing("$", with: "\\$"))\"\n")
        func matches() -> Bool {
            let size = panel.session.view.terminalDimensions
            return panel.session.text.contains("\(size.rows) \(size.cols)") && panel.session.text.contains("END")
        }
        func settles() async -> Bool {
            for _ in 0..<600 { if matches() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
            return false
        }
        #expect(await settles())
        let window = try #require(controller.window(controller.layout.windows[0].id)), before = pid(controller, id)
        controller.split(.right)
        let other = try #require(controller.focusedPanel)
        for step in 0..<6 {
            controller.reveal(other)
            controller.toggleZoom(nil)
            window.layoutIfNeeded()
            #expect(panel.session.view.isHiddenOrHasHiddenAncestor)
            let hidden = panel.session.view.frame.size
            window.setContentSize(NSSize(width: 900 + CGFloat(step) * 70, height: 620 + CGFloat(step % 3) * 60))
            window.layoutIfNeeded()
            #expect(panel.session.view.frame.size == hidden, "隐藏期间不改变尺寸")
            controller.toggleZoom(nil)
            controller.move(id, to: step % 2 == 0 ? .edge(target: other, edge: .bottom) : .swap(target: other))
            window.layoutIfNeeded()
            #expect(panel.session.view.frame.width > 100)
        }
        #expect(await settles())
        #expect(pid(controller, id) == before)
        await controller.shutdown()
    }
}

/// 标签页与拖放。
@Suite(.serialized) @MainActor struct WorkbenchTabs {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("ws-tabs-\(UUID().uuidString)")
    private final class Stub: PanelContent {
        let view = NSView()
        var title: String
        let restorableKind: PanelDescriptor.Kind
        var hasEnded = false { didSet { onChange?() } }
        var onChange: (() -> Void)?
        init(_ kind: PanelDescriptor.Kind) {
            restorableKind = kind
            title = if case let .terminal(name) = kind { name ?? "终端" } else { "其他" }
        }
    }

    private func make(_ store: LayoutStore? = nil) -> (WorkbenchController, LayoutStore) {
        let store = store ?? LayoutStore(url: root.appendingPathComponent("layout-v2.json"))
        let preferences = UserDefaults(suiteName: root.lastPathComponent)!
        preferences.set(true, forKey: "window.tabs.horizontal")
        let controller = WorkbenchController(store: store, showsWindows: false, preferences: preferences, makeContent: { Stub($0.kind) })
        controller.describe = { if case let .terminal(name) = $0 { "未创建 \(name ?? "")" } else { "" } }
        return (controller, store)
    }

    private func all<View: NSView>(_ type: View.Type, in view: NSView?) -> [View] {
        guard let view else { return [] }
        return ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private func window(_ controller: WorkbenchController, _ index: Int = 0) throws -> NSWindow {
        let window = try #require(controller.window(controller.layout.windows[index].id))
        window.layoutIfNeeded()
        return window
    }

    /// 工具栏在下一轮事件循环才放置自定义视图。
    private func bar(_ controller: WorkbenchController, _ index: Int = 0) async throws -> TabBar {
        let frame = try window(controller, index).contentView?.superview
        let deadline = ContinuousClock.now + .seconds(10)
        while all(TabBar.self, in: frame).isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(20))
        let bars = all(TabBar.self, in: frame)
        return try #require(bars.first)
    }

    @Test func tabsShowNamesMarksAndSurviveRestart() async throws {
        defer {
            UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let (controller, store) = make()
        controller.restore()
        let window = controller.layout.windows[0].id, first = controller.layout.windows[0].activeTab
        let server = controller.open(.terminal(directory: "服务"))
        controller.newTab(nil)
        let second = controller.layout.windows[0].activeTab
        #expect(controller.focusedPanel == nil && controller.content(server) != nil)
        #expect(try await bar(controller).items.map(\.title) == ["终端", "新标签页"])
        let build = controller.open(.terminal(directory: "构建"))
        #expect(controller.layout.tab(containing: build)?.id == second)
        #expect(try await bar(controller).items == [.init(id: first, title: "终端", isActive: false, isMarked: false), .init(id: second, title: "构建", isActive: true, isMarked: false)])
        // 前台的程序结束不提醒，后台的才提醒，切换过去后清除。
        (controller.content(build) as? Stub)?.hasEnded = true
        #expect(try await bar(controller).items.allSatisfy { !$0.isMarked })
        (controller.content(server) as? Stub)?.hasEnded = true
        #expect(try await bar(controller).items.map(\.isMarked) == [true, false])
        controller.activateTab(first)
        #expect(try await bar(controller).items.map(\.isMarked) == [false, false])
        controller.renameTab(second, to: "发布")
        controller.moveTab(second, to: 0)
        await controller.shutdown()

        let (restored, _) = make(store)
        restored.restore()
        #expect(restored.layout == controller.layout && restored.layout.windows[0].id == window)
        #expect(try await bar(restored).items.map(\.title) == ["发布", "终端"])
        #expect(restored.content(build) == nil, "后台标签页首次显示时才创建")
        restored.renameTab(second, to: "")
        #expect(try await bar(restored).items[0].title == "未创建 构建")
        restored.activateTab(second)
        #expect(restored.content(build) != nil && restored.focusedPanel == build)
        restored.closeTab(second)
        #expect(restored.layout.windows[0].tabs.map(\.id) == [first])
        await restored.shutdown()
    }

    @Test func tabBarFillsTheToolbarAndReordersByDragging() async throws {
        defer {
            UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let (controller, _) = make()
        controller.restore()
        for name in ["乙", "丙"] { controller.newTab(nil); controller.open(.terminal(directory: name)) }
        let window = try window(controller)
        window.setContentSize(NSSize(width: 1300, height: 700))
        let wide = try await bar(controller)
        #expect(wide.window != nil && wide.frame.width > 500, "\(wide.frame)")
        let frame = wide.convert(wide.bounds, to: nil)
        #expect(frame.minY >= window.contentLayoutRect.maxY - 0.5, "标签栏位于工具栏内")
        let ids = controller.layout.windows[0].tabs.map(\.id)
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, y: CGFloat = 20) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: wide.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let last = try #require(wide.accessibilityChildren()?[2] as? NSView)
        let history = controller.recentPanels
        for cancel in [false, true] {
            last.mouseDown(with: try mouse(.leftMouseDown, 460))
            last.mouseDragged(with: try mouse(.leftMouseDragged, 20))
            #expect(controller.layout.windows[0].tabs.map(\.id) == ids)
            if cancel {
                let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                    windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
                window.sendEvent(escape)
            }
            last.mouseUp(with: try mouse(.leftMouseUp, 20, y: cancel ? 20 : -60))
            #expect(controller.layout.windows[0].tabs.map(\.id) == ids && controller.recentPanels == history)
        }
        last.mouseDown(with: try mouse(.leftMouseDown, 460))
        last.mouseDragged(with: try mouse(.leftMouseDragged, 150))
        last.mouseUp(with: try mouse(.leftMouseUp, 150))
        #expect(controller.layout.windows[0].tabs.map(\.id) == [ids[0], ids[2], ids[1]], "只越过中间项")
        last.mouseDown(with: try mouse(.leftMouseDown, 260))
        last.mouseDragged(with: try mouse(.leftMouseDragged, 20))
        last.mouseUp(with: try mouse(.leftMouseUp, 20))
        #expect(controller.layout.windows[0].tabs.map(\.id) == [ids[2], ids[0], ids[1]])
        // 当前标签贴住内容区，标签和两个按钮都能点到。
        #expect(abs(frame.minY - window.contentLayoutRect.maxY) < 1, "\(frame) \(window.contentLayoutRect)")
        let root = try #require(window.contentView?.superview)
        func hit(_ point: NSPoint) -> NSView? { root.hitTest(root.convert(wide.convert(point, to: nil), from: nil)) }
        for button in [wide.addButton, wide.panelButton] {
            #expect(hit(NSPoint(x: button.frame.midX, y: button.frame.midY)) === button)
        }
        let tab = try #require(wide.accessibilityChildren()?.first as? NSView)
        #expect(tab.convert(tab.bounds, to: wide).maxY == wide.bounds.maxY && hit(NSPoint(x: 60, y: wide.bounds.maxY - 2)) === tab)
        // 拖动时标签跟随指针，松开后回到自己的位置。
        let home = tab.frame
        tab.mouseDown(with: try mouse(.leftMouseDown, 60))
        tab.mouseDragged(with: try mouse(.leftMouseDragged, 100))
        #expect(tab.frame.minX == home.minX + 40)
        tab.mouseDragged(with: try mouse(.leftMouseDragged, 330))
        tab.mouseUp(with: try mouse(.leftMouseUp, 330))
        #expect(controller.layout.windows[0].tabs.map(\.id) == [ids[0], ids[2], ids[1]] && tab.frame.minX > home.maxX && tab.frame.minX < home.maxX + 10)
        // 按钮在当前标签页新增窗口。
        wide.panelButton.performClick(nil)
        #expect(controller.layout.windows[0].tabs.count == 3 && controller.layout.windows[0].active.panels.map(\.kind).contains(.blank))
        for _ in 0..<20 { controller.newTab(nil) }
        #expect(!wide.panelButton.isEnabled, "空标签页本身就是选择列表")
        window.setContentSize(NSSize(width: 700, height: 500))
        let narrow = try await self.bar(controller)
        #expect(narrow === wide && wide.frame.width >= 90 && wide.frame.width < 640, "\(wide.frame)")
        #expect(wide.items.count == 23 && wide.items.last?.isActive == true)
        await controller.shutdown()
    }

    @Test func renamingInPlaceReturnsFocus() async throws {
        defer {
            UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let (controller, _) = make()
        controller.restore()
        let window = try window(controller), tab = controller.layout.windows[0].activeTab, bar = try await bar(controller)
        for (text, expected) in [("终端", nil), ("服务器", "服务器"), ("", nil)] as [(String, String?)] {
            bar.beginRenaming(tab)
            let editor = try #require(window.firstResponder as? NSTextView)
            editor.string = text
            editor.didChangeText()
            window.makeFirstResponder(nil)
            try await Task.sleep(for: .milliseconds(50))
            #expect(controller.layout.tab(tab)?.name == expected)
            let responder = window.firstResponder as? NSView
            #expect(responder?.isDescendant(of: controller.content(controller.focusedPanel!)!.view.superview!) == true, "焦点回到面板")
        }
        await controller.shutdown()
    }

    @Test func draggingAcrossTabsAndCancelling() async throws {
        defer {
            UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let (controller, _) = make()
        controller.restore()
        let first = try #require(controller.focusedPanel), home = controller.layout.windows[0].activeTab
        controller.split(.right)
        let moving = try #require(controller.focusedPanel), content = controller.content(moving)
        controller.newTab(nil)
        let target = controller.open(.terminal(directory: "乙")), other = controller.layout.windows[0].activeTab
        controller.activateTab(home)
        let bar = try await bar(controller), step = bar.frame.width > 420 ? CGFloat(202) : bar.frame.width / 2, point = CGPoint(x: step + 20, y: 14), start = ContinuousClock.now
        controller.dragChanged(isActive: true, succeeded: false)
        bar.hover(at: point, now: start)
        #expect(controller.layout.windows[0].activeTab == home)
        bar.hover(at: point, now: start + .milliseconds(600))
        #expect(controller.layout.windows[0].activeTab == other, "停留后切换")
        controller.dragChanged(isActive: false, succeeded: false)
        #expect(controller.layout.windows[0].activeTab == home, "取消后回到原标签页")

        controller.dragChanged(isActive: true, succeeded: false)
        controller.activateTab(other)
        let tiles = try #require(all(TileView.self, in: try window(controller).contentView).first)
        #expect(tiles.showDrop(of: moving, at: CGPoint(x: tiles.bounds.midX, y: tiles.bounds.midY)))
        #expect(!tiles.showDrop(of: target, at: CGPoint(x: tiles.bounds.midX, y: tiles.bounds.midY)))
        #expect(controller.move(moving, to: .edge(target: target, edge: .left)))
        controller.dragChanged(isActive: false, succeeded: true)
        #expect(controller.layout.windows[0].activeTab == other && controller.layout.tab(other)?.panels.map(\.id) == [moving, target])
        #expect(controller.content(moving) === content)
        // 跨 macOS 窗口移动，内容不重建。
        controller.moveToNewWindow(moving)
        #expect(controller.layout.windows.count == 2)
        controller.move(first, to: .swap(target: moving))
        #expect(controller.content(moving) === content && controller.layout.window(containing: first)?.id == controller.layout.windows[1].id)
        #expect(content?.view.window === controller.window(controller.layout.windows[0].id))
        await controller.shutdown()
    }

    @Test func tabsWithoutRoomOpenAndEmptyTabsClose() async throws {
        defer {
            UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let (controller, _) = make()
        controller.makeEmptyTab = { NSTextField(labelWithString: "空") }
        controller.restore()
        for _ in 0..<8 where controller.layout.windows[0].tabs.count == 1 { controller.open(.terminal(directory: nil)) }
        #expect(controller.layout.windows.count == 1 && controller.layout.windows[0].tabs.count == 2, "放不下时新建标签页，不再新建 macOS 窗口")
        controller.newTab(nil)
        let empty = try #require(all(NSTextField.self, in: try window(controller).contentView).first { $0.stringValue == "空" })
        #expect(!empty.isHidden && empty.frame.width > 100)
        #expect(controller.validateMenuItem(NSMenuItem(title: "", action: #selector(WorkbenchController.closePanel), keyEquivalent: "")))
        #expect(!controller.validateMenuItem(NSMenuItem(title: "", action: #selector(WorkbenchController.splitRight), keyEquivalent: "")))
        controller.closePanel(nil)
        #expect(controller.layout.windows[0].tabs.count == 2 && empty.isHidden)
        await controller.shutdown()
    }

    /// 图标按钮必须有名称，旁白才能读出。
    @Test func controlsHaveNames() async throws {
        defer {
            UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let store = LayoutStore(url: root.appendingPathComponent("layout-v2.json"))
        let preferences = UserDefaults(suiteName: root.lastPathComponent)!
        preferences.set(true, forKey: "window.tabs.horizontal")
        let controller = WorkbenchController(store: store, showsWindows: false, preferences: preferences, makeContent: { HeaderStub(name: "项目", kind: $0.kind) })
        controller.restore()
        let bar = try await bar(controller), frame = try window(controller).contentView?.superview
        let buttons = all(NSButton.self, in: frame).filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
        #expect(buttons.count >= 6)
        for button in buttons {
            let name = [button.accessibilityLabel(), button.accessibilityTitle(), button.title, button.toolTip].compactMap { $0 }.first { !$0.isEmpty }
            #expect(name != nil || button.accessibilitySubrole() != nil, "\(button.className) \(button.frame)")
        }
        let tab = try #require(bar.accessibilityChildren()?.first as? NSView)
        #expect(tab.accessibilityLabel() == "项目" && tab.accessibilityCustomActions()?.map(\.name) == ["关闭标签页", "重命名"])
        await controller.shutdown()
    }

    /// 离屏绘制整个窗口。设置 WORKSPACE_RENDER_DIR 可导出图片检查。
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func windowLaysOut(appearance: NSAppearance.Name) async throws {
        defer {
            UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let store = LayoutStore(url: root.appendingPathComponent("layout-v2.json"))
        let controller = WorkbenchController(store: store, showsWindows: false, makeContent: { HeaderStub(name: "项目", kind: $0.kind) })
        controller.restore()
        controller.split(.right)
        controller.split(.bottom)
        let marked = controller.layout.windows[0].activeTab
        controller.newTab(nil)
        controller.activateTab(marked)
        let window = try window(controller)
        window.appearance = NSAppearance(named: appearance)
        let tiles = try #require(all(TileView.self, in: window.contentView).first)
        _ = tiles.showDrop(of: controller.focusedPanel!, at: CGPoint(x: 200, y: 300))
        let frame = try #require(window.contentView?.superview)
        for _ in 0..<4 { window.layoutIfNeeded(); frame.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(30)) }
        let image = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: image)
        if let directory = ProcessInfo.processInfo.environment["WORKSPACE_RENDER_DIR"] {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("window-\(appearance == .aqua ? "light" : "dark").png")
            try image.representation(using: .png, properties: [:])?.write(to: url)
        }
        // 标签很多的窄窗口。
        for _ in 0..<9 { controller.newTab(nil) }
        controller.activateTab(marked)
        window.setContentSize(NSSize(width: 640, height: 360))
        for _ in 0..<4 { window.layoutIfNeeded(); frame.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(30)) }
        if let directory = ProcessInfo.processInfo.environment["WORKSPACE_RENDER_DIR"], let image = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
            frame.cacheDisplay(in: frame.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("tabs-narrow-\(appearance == .aqua ? "light" : "dark").png"))
        }
        await controller.shutdown()
    }
}

@MainActor private final class HeaderStub: PanelContent {
    let view = NSView()
    var title: String
    var symbol: String { "folder" }
    var status: PanelStatus? = PanelStatus("连接中断", level: .problem, action: ("重新连接", {}))
    let restorableKind: PanelDescriptor.Kind
    var onChange: (() -> Void)?
    var pinned = false
    init(name: String, kind: PanelDescriptor.Kind) { title = name; restorableKind = kind }
    var views: PanelViews? {
        PanelViews(available: [.terminal, .files, .git], current: .files, isPinned: pinned, branch: "feature/很长的分支名称-tiling-windows", select: { _ in }, togglePin: {}, showBranches: { _ in })
    }
}

@Suite @MainActor struct PanelHeaders {
    @Test func compactPanelKeepsContextAndWarning() throws {
        let name = String(repeating: "重名项目与很长的中文标题", count: 6)
        let source = HeaderStub(name: name, kind: .accounts)
        let panel = PanelView(panelID: UUID(), content: source)
        let header = panel.header
        panel.frame.size = NSSize(width: 150, height: 200)
        panel.layoutSubtreeIfNeeded()
        panel.update(isFocused: true, isZoomed: false, isAlone: false)
        let title = try #require(header.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == name })
        #expect(title.frame.width >= 36 && title.toolTip == name)
        #expect(header.subviews.contains { !$0.isHidden && ($0 as? NSTextField)?.stringValue == "文件" })
        #expect(header.subviews.contains { !$0.isHidden && $0.toolTip == "连接中断" })
        #expect(!header.menuButton.isHidden && header.menuButton.accessibilityLabel() == "面板菜单")
        let label = try #require(header.accessibilityLabel())
        for part in ["当前面板", name, "输入区域，文件", "连接中断", "重新连接"] { #expect(label.contains(part)) }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            panel.appearance = NSAppearance(named: appearance)
            panel.updateLayer()
            #expect(panel.layer?.borderWidth == (NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 3 : 2))
            for strong in [false, true] {
                panel.updateBorder(increasedContrast: strong)
                #expect(panel.layer?.borderWidth == (strong ? 3 : 2))
            }
            let bitmap = try #require(header.bitmapImageRepForCachingDisplay(in: header.bounds))
            header.cacheDisplay(in: header.bounds, to: bitmap)
            #expect(bitmap.pixelsWide >= 150)
        }
        panel.update(isFocused: false, isZoomed: false, isAlone: false)
        panel.updateLayer()
        #expect(panel.layer?.borderWidth == 1)
        #expect(header.accessibilityLabel()?.contains("当前面板") == false)
        #expect(!TabBar.shouldAnimate(requested: true, visible: true, reduceMotion: true))
        #expect(!TabBar.shouldAnimate(requested: true, visible: false, reduceMotion: false))
        #expect(TabBar.shouldAnimate(requested: true, visible: true, reduceMotion: false))
    }

    @Test func controlsCollapseInOrderAndCloseStaysVisible() {
        let content = HeaderStub(name: "一个名字相当长的项目 workspace-prototype", kind: .accounts), panel = PanelView(panelID: UUID(), content: content), header = panel.header
        func checkContext(_ width: CGFloat) {
            guard width >= 150 else { return }
            let label = header.subviews.contains { !$0.isHidden && ($0 as? NSTextField)?.stringValue == "文件" }
            #expect(label || !header.segments.isHidden || !header.viewsButton.isHidden, "宽 \(width) 缺少当前区域")
            #expect(header.subviews.contains { !$0.isHidden && $0.toolTip == "连接中断" }, "宽 \(width) 缺少告警")
        }
        for width in stride(from: CGFloat(120), through: 1000, by: 10) {
            header.setFrameSize(NSSize(width: width, height: PanelHeader.height))
            checkContext(width)
            let shown = header.subviews.filter { !$0.isHidden && $0.frame.width > 0 }.sorted { $0.frame.minX < $1.frame.minX }
            #expect(shown.last === header.closeButton && header.closeButton.frame.maxX <= width)
            #expect(shown[0].frame.minX >= 0)
            for (left, right) in zip(shown, shown.dropFirst()) { #expect(left.frame.maxX <= right.frame.minX + 0.5, "宽 \(width) 重叠") }
            #expect(!(header.branchButton.isHidden == false && width < 540))
            #expect(header.segments.isHidden == (width < 400))
            #expect(!(header.viewsButton.isHidden == false && width >= 400))
        }
        header.update(isFocused: true, isZoomed: true, hiddenCount: 12)
        for width in stride(from: CGFloat(120), through: 640, by: 10) {
            header.setFrameSize(NSSize(width: width, height: PanelHeader.height))
            checkContext(width)
            let shown = header.subviews.filter { !$0.isHidden && $0.frame.width > 0 }.sorted { $0.frame.minX < $1.frame.minX }
            for (left, right) in zip(shown, shown.dropFirst()) {
                #expect(left.frame.maxX <= right.frame.minX + 0.5, "放大时宽 \(width) 重叠")
            }
            #expect(header.zoomButton.toolTip?.contains("隐藏 12") == true)
            #expect(header.zoomButton.imagePosition == (width >= 300 ? NSControl.ImagePosition.imageLeading : .imageOnly))
        }
        header.update(isFocused: true, isZoomed: false)
        #expect(header.zoomButton.title.isEmpty)
        header.setFrameSize(NSSize(width: 900, height: PanelHeader.height))
        #expect(!header.branchButton.isHidden && !header.segments.isHidden && !header.actionButton.isHidden)
        content.pinned = true
        panel.refresh()
        #expect(header.segments.isHidden && header.viewsButton.isHidden)
        checkContext(900)
    }
}

extension WorkbenchTabs {
    /// 在离屏的真实 NSWindow 内命中内容。测试接收者只接受独立粘贴板。
    private final class InputProbe: NSView {
        var clicked: (() -> Void)?
        var text: String?
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { clicked?() }
        @objc func paste(_ sender: Any?) { text = (sender as? NSPasteboard)?.string(forType: .string) }
    }

    private final class Recipient: PanelContent {
        let probe = InputProbe()
        var view: NSView { probe }
        var title: String
        var restorableKind: PanelDescriptor.Kind
        var onChange: (() -> Void)?
        init(_ panel: PanelDescriptor) {
            title = panel.id.uuidString
            restorableKind = panel.kind
        }
    }

    @Test func localHeaderIsCreatedOnlyWhenNeeded() async throws {
        let name = "WorkspaceTests.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: name))
        defer {
            preferences.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let desk = WorkbenchController(store: LayoutStore(url: root.appendingPathComponent("layout-v2.json")),
                                       showsWindows: false, preferences: preferences, makeContent: { Recipient($0) })
        desk.restore()
        let window = try window(desk)
        let id = try #require(desk.focusedPanel)
        let source = try #require(desk.content(id) as? Recipient)
        let panel = try #require(source.view.superview as? PanelView)
        window.layoutIfNeeded()
        #expect(panel.integratedHeader && !panel.subviews.contains { $0 is PanelHeader })
        source.title = "改名后"
        source.onChange?()
        #expect(window.title == source.title && window.firstResponder === source.view)
        desk.toggleHorizontalTabs(nil)
        window.layoutIfNeeded()
        let header = try #require(panel.subviews.compactMap { $0 as? PanelHeader }.first)
        #expect(!header.isHidden && header.panelID == id && header.accessibilityLabel()?.contains(source.title) == true)
        #expect(header.makeMenu?().numberOfItems ?? 0 > 0)
        desk.toggleHorizontalTabs(nil)
        #expect(header.isHidden)
        desk.split(.right)
        window.layoutIfNeeded()
        #expect(!header.isHidden && header === panel.header && source.view.superview === panel)
        await desk.shutdown()
    }

    @Test func clickAndPasteReachOneActivePaneAcrossWindows() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let desk = WorkbenchController(store: LayoutStore(url: root.appendingPathComponent("layout-v2.json")),
                                       showsWindows: false, makeContent: { Recipient($0) })
        desk.restore()
        let main = try #require(desk.focusedWindow)
        let host = try window(desk)
        let window = try #require(host as? ClickTrackingWindow)
        desk.split(.right)
        desk.split(.bottom)
        desk.focus(toward: .left)
        desk.split(.bottom)
        let peers = try #require(desk.layout.window(main)?.panels.map(\.id))
        try #require(peers.count == 4)
        let other = desk.openWindow(.accounts)
        let otherWindow = try #require(desk.focusedWindow)
        let outside = try #require(desk.window(otherWindow))
        window.layoutIfNeeded()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let receivers = try desk.layout.panels.map { try #require(desk.content($0.id) as? Recipient) }
        let header = try #require(window.toolbar?.items.first?.view as? WindowBar)
        for (number, id) in peers.enumerated() {
            let target = try #require(desk.content(id) as? Recipient)
            let probe = target.probe
            var hits = 0
            probe.clicked = {
                hits += 1
                #expect(desk.focusedPanel == id && desk.focusedWindow == main)
                #expect(window.firstResponder === probe && header.header.panelID == id && window.title == target.title)
            }
            let point = probe.convert(NSPoint(x: 32, y: 40), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 1,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            // 不可见窗口的 AppKit 不下发鼠标事件。经过生产命中路径后，用同一坐标复核再交给控件。
            let hit = try #require(window.trackMouseDown(event))
            window.layoutIfNeeded()
            let frame = try #require(window.contentView?.superview)
            try #require(hit === probe && frame.hitTest(frame.convert(point, from: nil)) === hit)
            hit.mouseDown(with: event)
            probe.clicked = nil
            #expect(hits == 1 && desk.focusedPanel == id)
            #expect(desk.layout.window(main)?.active.visible?.panels.map(\.id) == peers)
            #expect(outside.firstResponder === desk.content(other)?.view)
            board.clearContents()
            let payload = "测试片段 \(number)"
            try #require(board.setString(payload, forType: .string))
            #expect(window.firstResponder?.tryToPerform(#selector(NSText.paste(_:)), with: board) == true)
            #expect(probe.text == payload && receivers.filter { $0.probe.text == payload }.count == 1)
        }
        let moving = try #require(peers.last)
        let tiles = try #require(desk.surface(main)?.tiles)
        let target = try #require(desk.content(peers[0])?.view.superview)
        let point = NSPoint(x: target.frame.maxX - 25, y: target.frame.midY)
        try #require(tiles.showDrop(of: moving, at: point))
        let preview = try #require(tiles.previewFrame)
        try #require(desk.move(moving, to: .edge(target: peers[0], edge: .right)))
        #expect(desk.content(moving)?.view.superview?.frame == preview)
        #expect(!tiles.showDrop(of: moving, at: NSPoint(x: -10, y: 0)) && tiles.previewFrame == nil)
        try #require(desk.move(moving, to: .swap(target: other)))
        #expect(outside.firstResponder === desk.content(moving)?.view)
        #expect(window.firstResponder === desk.content(other)?.view)
        #expect(desk.recentPanels.count == Set(desk.recentPanels).count)
        await desk.shutdown()
    }

    @Test func hoverOnAnUnloadedTabDoesNotCreateOrSaveASession() async throws {
        defer {
            UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let (desk, store) = make()
        let cold = PanelDescriptor(kind: .terminal(directory: "冷启动"))
        let warm = PanelDescriptor(kind: .terminal(directory: "运行中"))
        var layout = WorkspaceLayout()
        let windowID = layout.openWindow(cold)
        let target = layout.windows[0].activeTab
        let added = layout.addTab(warm, in: windowID)
        let home = try #require(added)
        try store.save(layout)
        desk.toggleHorizontalTabs(nil)
        desk.restore()
        let window = try window(desk), surface = try #require(desk.surface(windowID))
        let previous = window.firstResponder, history = desk.recentPanels
        for width in [1280, 640] {
            window.setContentSize(NSSize(width: width, height: 700))
            window.layoutIfNeeded()
            let point = CGPoint(x: 54, y: 60), now = ContinuousClock.now
            desk.dragChanged(isActive: true, succeeded: false)
            if !surface.pinned {
                let toolbar = try #require(window.toolbar?.items.first?.view as? WindowBar)
                let button = NSPoint(x: toolbar.sidebar.frame.midX, y: toolbar.sidebar.frame.midY)
                toolbar.hover(at: button, now: now)
                #expect(!surface.overlay)
                toolbar.hover(at: button, now: now + .milliseconds(600))
                #expect(surface.overlay)
            }
            let sidebar = surface.sidebar
            try #require(!sidebar.isHidden)
            sidebar.hover(at: point, now: now)
            #expect(desk.layout.window(windowID)?.activeTab == home)
            sidebar.hover(at: point, now: now + .milliseconds(600))
            window.layoutIfNeeded()
            try #require(desk.layout.window(windowID)?.activeTab == target)
            #expect(desk.content(cold.id) == nil && desk.recentPanels == history)
            if width == 640 { try await Task.sleep(for: .milliseconds(550)) }
            #expect(store.load()?.window(windowID)?.activeTab == home)
            desk.dragChanged(isActive: false, succeeded: false)
            window.layoutIfNeeded()
            #expect(desk.layout.window(windowID)?.activeTab == home && window.firstResponder === previous)
            #expect(desk.content(cold.id) == nil && desk.recentPanels == history)
        }
        desk.activateTab(target)
        #expect(desk.content(cold.id) != nil && desk.previousPanelID == warm.id)
        await desk.shutdown()
    }
}
