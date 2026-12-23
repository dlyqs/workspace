import AppKit
import GitKit
@testable import ProjectKit
import Testing
@testable import WorkspaceApp
import TerminalKit
import WorkbenchKit
import WorkspaceCore

/// 项目与工作台的装配。窗口只在内存中创建，从不显示。
@Suite(.serialized) @MainActor struct ProjectWindows {
    private func make(_ box: Fixture) -> (WorkbenchController, ProjectCoordinator) {
        var workbench: WorkbenchController!
        let coordinator = ProjectCoordinator(library: box.library) { workbench }
        workbench = WorkbenchController(
            store: LayoutStore(url: box.root.appendingPathComponent("support/layout-v2.json")), showsWindows: false,
            makeContent: { panel in
                if case let .terminal(directory) = panel.kind { return TerminalPanel(directory: directory) }
                return coordinator.makeContent(panel)!
            })
        workbench.panelCommands = { coordinator.commands(for: $0) }
        return (workbench, coordinator)
    }

    private func panels(_ workbench: WorkbenchController) -> [ProjectPanel] { workbench.contents.compactMap { $0 as? ProjectPanel } }
    private func pid(_ panel: ProjectPanel) -> pid_t? { if case let .running(pid) = panel.terminal?.session.state { pid } else { nil } }

    private func repository(_ box: Fixture) async throws {
        try await box.git("init", "-q")
        try box.write("a.txt", "1\n")
        try box.write("b.txt", "2\n")
        try await box.commit("init")
        try box.write("a.txt", "2\n")
    }

    @Test func switchingViewsKeepsTheTerminal() async throws {
        try await withFixture { box in
            try await repository(box)
            let (workbench, coordinator) = make(box)
            workbench.restore()
            #expect(coordinator.current == nil)
            #expect(coordinator.open(box.project.path) && !coordinator.open(box.root.path + "/没有"))
            let panel = try #require(panels(workbench).first), terminal = try #require(panel.terminal), model = panel.model
            try await wait { model.availableViews.count == 3 }
            let before = try #require(pid(panel)), view = terminal.view
            terminal.session.send("echo 标记$((40+2)); sleep 300\n")
            try await wait { terminal.session.text.contains("标记42") && terminal.session.foregroundProgram == "sleep" }
            #expect(panel.closeWarning?.contains("未显示") == false)
            let window = try #require(workbench.window(workbench.layout.windows[0].id))
            for step in 0..<12 {
                panel.views?.select([.files, .git, .terminal][step % 3])
                window.setContentSize(NSSize(width: 1000 + CGFloat(step) * 30, height: 700))
                window.layoutIfNeeded()
                #expect(pid(panel) == before && terminal.view === view && view.isHidden == (step % 3 != 2))
                let responder = window.firstResponder as? NSView
                #expect(responder?.isHiddenOrHasHiddenAncestor != true, "隐藏的视图仍在接收键盘输入")
            }
            #expect(terminal.session.text.contains("标记42"))
            // 多次操作后，一次外部变化只引起少量更新。
            try await Task.sleep(for: .milliseconds(50))
            let updates = panel.updates
            model.session.notice = nil
            model.session.trust()
            try await wait { model.session.status != nil }
            try await Task.sleep(for: .milliseconds(100))
            #expect(panel.updates - updates < 8, "\(panel.updates - updates)")
            window.layoutIfNeeded()
            #expect(view.frame.size == view.superview!.bounds.size)
            // 隐藏的终端有程序在运行时，关闭前也要提醒。
            model.select(.files)
            #expect(panel.closeWarning?.contains("sleep") == true && panel.closeWarning?.contains("未显示") == true)
            await workbench.shutdown()
            #expect(pid(panel) == nil)
        }
    }

    @Test func windowsOfOneProjectAreIndependentButShareGit() async throws {
        try await withFixture { box in
            try await repository(box)
            var (workbench, coordinator) = make(box)
            workbench.restore()
            coordinator.open(box.project.path)
            coordinator.open(box.project.path)
            #expect(panels(workbench).count == 1, "已打开时切换过去")
            coordinator.open(box.project.path, reuses: false)
            var (first, second) = (panels(workbench)[0], panels(workbench)[1])
            let session = first.model.session
            #expect(second.model.session === session && pid(first) != nil && pid(second) != nil && pid(first) != pid(second))
            session.trust()
            try await wait { session.status?.changes.count == 1 }
            second.model.show(.changes)
            second.model.togglePin()
            first.model.showFile(session.path + "/b.txt")
            first.model.showFile(session.path + "/a.txt")
            #expect(first.model.view == .files && second.model.view == .git && second.model.viewer == nil)
            #expect(first.model.treeSelection == session.path + "/a.txt" && second.model.treeSelection == nil)
            second.model.select(.terminal)
            #expect(second.model.view == .git, "固定后不能切换")
            // 固定为 Git 的窗口打开文件时，另开一个窗口。
            second.model.showFile(session.path + "/b.txt")
            #expect(panels(workbench).count == 3 && second.model.view == .git)
            #expect(coordinator.current?.file == session.path + "/b.txt")
            workbench.close(try #require(workbench.focusedPanel))
            try box.write("c.txt", "3\n")
            try await wait { session.status?.changes.count == 2 }
            #expect(first.model.branch == "main" && second.model.branch == "main")

            first.model.select(.terminal)
            first.model.togglePin()
            await workbench.shutdown()
            (workbench, coordinator) = make(box)
            workbench.restore()
            // 后台标签页首次显示时才创建内容。
            for tab in workbench.layout.windows[0].tabs { workbench.activateTab(tab.id) }
            (first, second) = (panels(workbench)[0], panels(workbench)[1])
            #expect(first.model.view == .terminal && first.model.isPinned && first.model.file == session.path + "/a.txt")
            #expect(first.model.viewer == nil, "文件视图尚未显示，不应创建")
            #expect(second.model.view == .git && second.model.isPinned && second.model.section == .changes && second.terminal == nil)
            await workbench.shutdown()
        }
    }

    @Test func commandsFollowTheFocusedWindow() async throws {
        try await withFixture { box in
            try await repository(box)
            let (workbench, coordinator) = make(box), commands = ProjectCommands(coordinator: coordinator)
            @MainActor func isEnabled(_ action: Selector) -> Bool { commands.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: "")) }
            workbench.restore()
            let terminal = try #require(workbench.focusedPanel)
            for action in [#selector(ProjectCommands.showLog), #selector(ProjectCommands.showFiles), #selector(ProjectCommands.fetch), #selector(ProjectCommands.newBranch)] {
                #expect(!isEnabled(action))
            }
            #expect(isEnabled(#selector(ProjectCommands.openFolder)))
            coordinator.open(box.project.path)
            let model = try #require(coordinator.current)
            model.session.trust()
            try await wait { model.session.status != nil }
            #expect(isEnabled(#selector(ProjectCommands.showLog)) && isEnabled(#selector(ProjectCommands.newBranch)))
            commands.showLog(nil)
            #expect(model.view == .git && model.section == .log)
            workbench.reveal(terminal)
            #expect(coordinator.current == nil && !isEnabled(#selector(ProjectCommands.newBranch)))
            // 从项目分屏得到项目目录中的普通终端。
            coordinator.open(box.project.path)
            workbench.split(.bottom)
            #expect(workbench.focusedPanel.flatMap { workbench.layout.panel($0) }?.kind == .terminal(directory: model.session.path))
            await workbench.shutdown()
        }
    }

    @Test func terminalsBecomeProjectsInPlace() async throws {
        try await withFixture { box in
            try await repository(box)
            try box.write("子目录/x", "")
            let (workbench, _) = make(box)
            workbench.restore()
            let id = workbench.open(.terminal(directory: box.project.path + "/子目录"))
            let terminal = try #require(workbench.content(id) as? TerminalPanel)
            guard case let .running(before) = terminal.session.state else { Issue.record("终端未启动"); return }
            try await wait { terminal.currentDirectory?.hasSuffix("子目录") == true }
            let command = try #require(workbench.panelCommands?(id).first)
            #expect(command.title == "作为项目打开")
            command.perform()
            let panel = try #require(workbench.content(id) as? ProjectPanel)
            #expect(panel.terminal === terminal && pid(panel) == before && panel.model.session.path == box.project.path)
            workbench.window(workbench.layout.windows[0].id)?.layoutIfNeeded()
            #expect(terminal.view.window != nil && terminal.view.frame.width > 100)
            #expect(workbench.panelCommands?(id).isEmpty == true)
            await workbench.shutdown()
        }
    }
}

@Suite @MainActor struct CodeLayout {
    /// 行号与底色按固定行高定位，必须与实际排版一致。
    @Test func everyLineHasTheSameHeight() throws {
        let samples = ["plain", "", "中文与 English", "表情 👩‍👩‍👧 é", "\tآلعربية", "ไทย ๆ", String(repeating: "长", count: 9000)]
        let container = CodeContainer()
        container.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        container.show(CodeContent(file: (0..<70).map { samples[$0 % samples.count] }.joined(separator: "\r\n")), identity: "x")
        let layout = try #require(container.textView.layoutManager), text = container.textView.string as NSString
        layout.ensureLayout(for: container.textView.textContainer!)
        var line = 0
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) { _, _, range, _ in
            let glyph = layout.glyphIndexForCharacter(at: min(range.location, text.length - 1))
            let frame = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            #expect(abs(frame.minY - CGFloat(line) * CodeContainer.lineHeight) < 0.01, "第 \(line + 1) 行")
            line += 1
        }
        #expect(line == 70)
    }

    @Test func largeFilesAppearQuickly() async throws {
        let text = String(repeating: "let value = 12345 // 一行普通的源码内容\n", count: 200_000)
        #expect(text.utf8.count > 9 << 20)
        let start = ContinuousClock.now
        let content = CodeContent(file: text), built = ContinuousClock.now
        let container = CodeContainer()
        container.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        container.show(content, identity: "x")
        let image = try #require(container.bitmapImageRepForCachingDisplay(in: container.bounds))
        container.cacheDisplay(in: container.bounds, to: image)
        print("10 MiB 源码：后台准备 \(built - start)，主线程首屏 \(ContinuousClock.now - built)")
        #expect(content.lineCount == 200_001)
    }
}
