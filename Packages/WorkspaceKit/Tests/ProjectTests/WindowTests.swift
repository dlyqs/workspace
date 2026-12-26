import AppKit
import GitKit
@testable import ProjectKit
import Testing
@testable import WorkspaceApp
import TerminalKit
@testable import WorkbenchKit
import WorkspaceCore

/// 项目与工作台的装配。窗口只在内存中创建，从不显示。
@Suite(.serialized) @MainActor struct ProjectWindows {
    func make(_ box: Fixture) -> (WorkbenchController, ProjectCoordinator) {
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
    func pid(_ panel: ProjectPanel) -> pid_t? { if case let .running(pid) = panel.terminal?.session.state { pid } else { nil } }

    private func repository(_ box: Fixture) async throws {
        try await box.git("init", "-q")
        try box.write("a.txt", "1\n")
        try box.write("b.txt", "2\n")
        try await box.commit("init")
        try box.write("a.txt", "2\n")
    }

    func shift(_ down: Bool, _ time: Double, code: UInt16 = 56, extra: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: down ? extra.union(.shift) : extra,
                                      timestamp: time, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                      isARepeat: false, keyCode: code))
    }

    @Test func onlyTwoCleanShiftTaps() throws {
        var gesture = ShiftGesture()
        let press = try shift(true, 0), release = try shift(false, 0.07)
        let second = try shift(true, 0.18), up = try shift(false, 0.22)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0.1,
                                               windowNumber: 0, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        let drag = try #require(NSEvent.mouseEvent(with: .leftMouseDragged, location: .zero, modifierFlags: [], timestamp: 0.1,
                                                 windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        for sequence in [[press, release], [press, release, second, try shift(false, 0.45)], [press, press, release, second, up],
                         [press, release, key, second, up], [press, release, drag, second, up],
                         [press, release, try shift(true, 0.12, extra: .command), up], [press, try shift(false, 0.1, code: 60), second, up]] {
            gesture = ShiftGesture()
            for event in sequence { let triggered = gesture.observe(event); #expect(!triggered) }
        }
        gesture = ShiftGesture()
        for event in [press, release, second] { let triggered = gesture.observe(event); #expect(!triggered) }
        let triggered = gesture.observe(up)
        #expect(triggered)
    }

    @Test func findFileFromRunningTerminal() async throws {
        try await withFixture { box in
            try box.write("源码/main.swift", (1...90).map { "第\($0)行" }.joined(separator: "\n"))
            try box.write("样例/main.swift", "另一个文件")
            let (desk, projects) = make(box)
            let palette = FilePalette(projects: projects)
            desk.showFileSearch = { _ = palette.make($0) }
            desk.onLayoutChange = { palette.checkOrigin() }
            projects.open(box.project.path)
            projects.current?.select(.terminal)
            let panel = try #require(panels(desk).first), terminal = try #require(panel.terminal)
            let window = try #require(panel.view.window as? ClickTrackingWindow), pidBefore = try #require(pid(panel))
            window.layoutIfNeeded()
            terminal.session.send("cd 源码; echo 检查$((6*7)); sleep 300\n")
            try await wait { terminal.session.text.contains("检查42") && terminal.session.foregroundProgram == "sleep" }
            #expect(window.makeFirstResponder(terminal.focusView))
            let original = window.firstResponder
            #expect(!window.mouseButtonDown())
            window.mouseButtonDown = { true }
            for i in 0..<4 { window.sendEvent(try shift(i % 2 == 0, Double(i) * 0.05)) }
            #expect(palette.panel == nil && window.firstResponder === original)
            window.mouseButtonDown = { false }
            for i in 0..<4 { window.sendEvent(try shift(i % 2 == 0, 1 + Double(i) * 0.05)) }
            let first = try #require(palette.panel)
            let field = try #require(first.initialFirstResponder as? NSTextField)
            let model = try #require(palette.model)
            try await wait { model.results.count == 2 }
            #expect(model.session.path == box.project.path)
            #expect(palette.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:))))
            #expect(palette.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
            #expect(palette.panel == nil && original === window.firstResponder && projects.current?.file == nil)
            #expect(model.session.recentFiles.isEmpty && projects.current?.view == .terminal && pid(panel) == pidBefore)

            let commands = ProjectCommands(coordinator: projects)
            let menu = MainMenu.make(workbench: desk, projects: commands)
            let items = menu.items.compactMap { $0.submenu?.item(withTitle: "在项目中查找文件") }
            let item = try #require(items.first)
            #expect(desk.validateMenuItem(item))
            let action = try #require(item.action)
            #expect(NSApplication.shared.sendAction(action, to: item.target, from: item))
            let search = try #require(palette.model), input = try #require(palette.panel?.initialFirstResponder as? NSTextField)
            input.stringValue = "源码/main.swift:5"
            palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: input))
            try await wait { search.selected?.line == 5 }
            #expect(search.selected?.path == "源码/main.swift")
            #expect(palette.control(input, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
            try await wait { panel.model.viewer?.jump?.line == 5 }
            window.layoutIfNeeded()
            #expect(palette.panel == nil && projects.current === panel.model && panel.model.view == .files)
            @MainActor func code(in view: NSView) -> CodeContainer? {
                if let view = view as? CodeContainer { return view }
                for child in view.subviews { if let found = code(in: child) { return found } }
                return nil
            }
            try await wait { window.layoutIfNeeded(); return code(in: panel.view) != nil }
            let shown = try #require(code(in: panel.view))
            try await wait(.seconds(1)) { shown.topLine == 5 }
            #expect(shown.textView.highlightedLine == 5)
            #expect(search.session.recentFiles == [RecentFile(path: "源码/main.swift", line: 5)])
            #expect(window.firstResponder !== terminal.focusView)
            commands.showTerminal(nil)
            #expect(panel.terminal === terminal && pid(panel) == pidBefore && terminal.session.text.contains("检查42"))
            #expect(desk.layout.panels.count == 1)
            await desk.shutdown()
        }
    }

    @Test func filePaletteUsesTheAnnouncedDestination() async throws {
        try await withFixture { box in
            try box.write("index.txt", "1\n2\n3")
            let (desk, projects) = make(box)
            let palette = FilePalette(projects: projects)
            desk.onLayoutChange = { palette.checkOrigin() }
            let root = box.project.path
            let file = FileMatch(path: "index.txt", line: 2)
            let first = desk.open(.project(ProjectPane(path: root, view: .files)))
            let window = try #require(desk.focusedWindow.flatMap(desk.window))
            window.layoutIfNeeded()
            let pinned = desk.open(.project(ProjectPane(path: root, view: .terminal, isPinned: true)))
            window.layoutIfNeeded()
            #expect(projects.fileDestination(pinned) == .existing(first, "示例项目"))
            _ = try #require(palette.make(pinned))
            palette.confirm(file)
            try await wait { desk.focusedPanel == first }
            #expect(desk.layout.panels.count == 2 && projects.current?.viewer?.currentLine == 2)
            #expect((desk.content(pinned) as? ProjectPanel)?.model.view == .terminal)
            desk.reveal(pinned)
            let container = try #require(palette.make(pinned))
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                                    windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                                    isARepeat: false, keyCode: 36))
            #expect(container.performKeyEquivalent(with: key))
            try await wait { desk.layout.windows[0].tabs.count == 2 }
            #expect(projects.current?.view == .files && projects.current?.viewer?.currentLine == 2)
            desk.reveal(pinned)
            desk.close(first)
            window.setContentSize(NSSize(width: 420, height: 400))
            window.layoutIfNeeded()
            #expect(projects.fileDestination(pinned) == .newTab)
            _ = try #require(palette.make(pinned))
            palette.confirm(file)
            desk.newTab(nil)
            #expect(palette.panel == nil)
            try await Task.sleep(for: .milliseconds(30))
            #expect(desk.layout.panels.count == 2 && desk.focusedPanel == nil)
            await desk.shutdown()
        }
    }

    @Test func conversionAndCancelledOpenPreserveTheSession() async throws {
        try await withFixture { box in
            try box.write("example.txt", "a\nb")
            let (desk, projects) = make(box)
            let palette = FilePalette(projects: projects)
            let id = desk.open(.terminal(directory: box.project.path))
            let terminal = try #require(desk.content(id) as? TerminalPanel)
            let before = terminal.session.state
            _ = try #require(palette.make(id))
            #expect(palette.proposedRoot == box.project.path && projects.current == nil)
            palette.close()
            #expect(desk.content(id) === terminal && box.library.records.isEmpty)
            _ = try #require(palette.make(id))
            palette.convert()
            let model = try #require(palette.model)
            #expect(terminal.session.state == before && projects.current?.view == .terminal)
            let opening = FileMatch(path: "example.txt", line: 1)
            palette.confirm(opening)
            model.query = "abc"
            try await Task.sleep(for: .milliseconds(20))
            #expect(projects.current?.file == nil && model.session.recentFiles.isEmpty)
            palette.confirm(FileMatch(path: "example.txt", line: 99))
            try await Task.sleep(for: .milliseconds(20))
            #expect(projects.current?.file == nil && palette.panel != nil)
            let close = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                                      windowNumber: 0, context: nil, characters: "w", charactersIgnoringModifiers: "w",
                                                      isARepeat: false, keyCode: 13))
            let container = try #require(palette.panel)
            #expect(container.performKeyEquivalent(with: close))
            #expect(desk.focusedPanel == id && palette.panel == nil && terminal.session.state == before)
            await desk.shutdown()
        }
    }

    @Test func extendedKeyboardReceivesBothReleases() async throws {
        try await withFixture { box in
            let (desk, projects) = make(box)
            let palette = FilePalette(projects: projects)
            desk.showFileSearch = { _ = palette.make($0) }
            projects.open(box.project.path)
            projects.current?.select(.terminal)
            let panel = try #require(panels(desk).first), terminal = try #require(panel.terminal)
            let window = try #require(panel.view.window)
            window.layoutIfNeeded()
            #expect(window.makeFirstResponder(terminal.focusView))
            // 打开 Kitty reportAllKeys + reportEvents，读回两次独立的按下和释放。
            let expected = Data(String(repeating: "\u{1B}[57441;2u\u{1B}[57441;1:3u", count: 2).utf8)
            let url = box.root.appendingPathComponent("keys")
            terminal.session.send("stty raw -echo; printf '\\033[>11uREADY%d' $((5+6)); dd bs=1 count=\(expected.count) of=../keys 2>/dev/null; printf '\\033[<u'; stty sane\n")
            try await wait { terminal.session.text.contains("READY11") }
            for i in 0..<4 { window.sendEvent(try shift(i % 2 == 0, 2 + Double(i) * 0.04)) }
            #expect(palette.panel != nil)
            try await Task.sleep(for: .milliseconds(150))
            let received = try? Data(contentsOf: url)
            #expect(received == expected)
            palette.close()
            await desk.shutdown()
        }
    }

    @Test func finderAndDocumentNavigationRememberOnlyConfirmedFiles() async throws {
        try await withFixture { box in
            try box.write("guide.md", "# 首页\n\n[跳转](text.md#details)")
            try box.write("text.md", "# Text\n\n## Details")
            let (desk, projects) = make(box)
            projects.open(box.project.path)
            projects.openDocument(box.project.appendingPathComponent("guide.md"))
            let viewer = try #require(projects.current?.viewer)
            await viewer.finishLoading()
            #expect(viewer.session.recentFiles.first?.path == "guide.md")
            viewer.follow("text.md#details")
            await viewer.finishLoading()
            #expect(viewer.session.recentFiles.first == RecentFile(path: "text.md", line: 3))
            projects.openDocument(box.project.appendingPathComponent("guide.md"))
            await viewer.finishLoading()
            #expect(viewer.session.recentFiles.map(\.path) == ["guide.md", "text.md"])
            let folder = box.root.appendingPathComponent("other/示例项目")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            projects.open(folder.path, inNewTab: true)
            let second = try #require(projects.current?.session)
            #expect(second.recentFiles.isEmpty && projects.searchTitle(second) == "other/示例项目")
            await desk.shutdown()
        }
    }

    @Test func interruptedAndComposingInputDoesNotSearch() async throws {
        try await withFixture { box in
            let (desk, projects) = make(box)
            let palette = FilePalette(projects: projects)
            desk.showFileSearch = { _ = palette.make($0) }
            projects.open(box.project.path)
            projects.current?.select(.terminal)
            let first = try #require(panels(desk).first)
            let window = try #require(first.view.window)
            let terminal = try #require(first.terminal?.session.view)
            #expect(window.makeFirstResponder(terminal))
            window.sendEvent(try shift(true, 1))
            window.sendEvent(try shift(false, 1.05))
            let second = desk.openWindow(.project(ProjectPane(path: box.project.path)))
            let other = try #require(desk.content(second)?.view.window)
            other.sendEvent(try shift(true, 1.1))
            other.sendEvent(try shift(false, 1.2))
            #expect(palette.panel == nil)
            desk.reveal(try #require(desk.layout.panels.first?.id))
            terminal.setMarkedText("输入", selectedRange: NSRange(location: 0, length: 2),
                                   replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(terminal.hasMarkedText())
            for i in 0..<4 { window.sendEvent(try shift(i % 2 == 0, 2 + Double(i) * 0.04)) }
            #expect(palette.panel == nil)
            terminal.unmarkText()
            let id = try #require(desk.focusedPanel)
            let popup = try #require(palette.make(id))
            let input = try #require(popup.initialFirstResponder as? NSTextField)
            let editor = NSTextView()
            editor.setMarkedText("测试", selectedRange: NSRange(location: 0, length: 2), replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(!palette.control(input, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
            #expect(!palette.control(input, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
            #expect(palette.panel === popup)
            palette.close()
            await desk.shutdown()
        }
    }

    @Test func switchingViewsKeepsTheTerminal() async throws {
        try await withFixture { box in
            try await repository(box)
            let (workbench, coordinator) = make(box)
            workbench.restore()
            #expect(coordinator.current == nil)
            #expect(coordinator.open(box.project.path) && !coordinator.open(box.root.path + "/没有"))
            coordinator.current?.select(.terminal)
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
            #expect(first.terminal == nil && second.terminal == nil)
            first.model.select(.terminal)
            second.model.select(.terminal)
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

extension ProjectWindows {
    /// 固定样本，默认不在快速回归时创建五万个文件。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKSPACE_FILE_BENCH"] == "1"))
    func fileSearchBenchmark() async throws {
        try await withFixture { box in
            let root = box.project
            try await Task.detached {
                let manager = FileManager.default
                for i in 0..<100 {
                    let folder = root.appendingPathComponent(String(format: "src%02d", i))
                    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                    for j in 0..<500 {
                        let name = switch j {
                        case 0: "main.swift"
                        case 1: "中文入口.txt"
                        case 2: "ProjectWindowModel.swift"
                        default: String(format: "Module%03d.swift", j)
                        }
                        try Data().write(to: folder.appendingPathComponent(name))
                    }
                }
                for name in [".build", "node_modules", "empty"] {
                    let folder = root.appendingPathComponent(name)
                    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                    if name != "empty" { try Data().write(to: folder.appendingPathComponent("extra.swift")) }
                }
                try manager.createSymbolicLink(atPath: root.path + "/bad", withDestinationPath: root.path + "/absent")
            }.value
            let (desk, projects) = make(box)
            let palette = FilePalette(projects: projects)
            desk.showFileSearch = { _ = palette.make($0) }
            projects.open(root.path)
            let panel = try #require(panels(desk).first)
            let window = try #require(panel.view.window)
            window.layoutIfNeeded()
            #expect(window.makeFirstResponder(panel.focusView))
            let baseline = Self.memory()
            var peak = baseline
            var latency: [Double] = [], queries: [Double] = [], cancels: [Double] = []
            let tests = [("main.swift", "src00/main.swift"), ("src77/main.swift:5", "src77/main.swift"),
                         ("中文", "src00/中文入口.txt"), ("PWinM", "src00/ProjectWindowModel.swift"),
                         ("module490", "src00/Module490.swift"), ("mod", "src00/Module003.swift")]
            let now = { ProcessInfo.processInfo.systemUptime * 1000 }
            for n in 0..<31 {
                for i in 0..<3 { window.sendEvent(try shift(i != 1, Double(n) + Double(i) * 0.05)) }
                let up = try shift(false, Double(n) + 0.15)
                let start = now()
                window.sendEvent(up)
                let popup = try #require(palette.panel), field = try #require(popup.initialFirstResponder as? NSTextField)
                popup.layoutIfNeeded()
                try #require(popup.makeFirstResponder(field))
                latency.append(now() - start)
                let model = try #require(palette.model)
                if n == 0 {
                    while model.results.isEmpty && now() - start < 30000 { try await Task.sleep(for: .milliseconds(1)) }
                    let first = now() - start
                    while model.session.fileIndex.scanning && now() - start < 30000 {
                        peak = max(peak, Self.memory())
                        try await Task.sleep(for: .milliseconds(2))
                    }
                    print(String(format: "首次输入 %.2f ms，首批 %.2f ms，完成 %.2f ms", latency[0], first, now() - start))
                    try #require(model.session.fileIndex.listing.entries.count == 50000)
                } else {
                    for (query, expected) in tests {
                        let start = now()
                        field.stringValue = query
                        palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
                        while model.searching && now() - start < 5000 { try await Task.sleep(for: .microseconds(250)) }
                        queries.append(now() - start)
                        #expect(model.selected?.path == expected)
                        peak = max(peak, Self.memory())
                    }
                }
                model.query = "unmatched"
                let cancel = now()
                palette.close()
                cancels.append(now() - cancel)
            }
            func report(_ name: String, _ values: [Double]) {
                let sorted = values.sorted()
                print(String(format: "%@ n=%d P50 %.2f / P95 %.2f / max %.2f ms", name, sorted.count, sorted[sorted.count/2],
                             sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1], sorted.last!))
            }
            report("热态输入", Array(latency.dropFirst()))
            report("热态查询", queries)
            report("取消", cancels)
            #expect(latency.dropFirst().sorted()[28] <= 100)
            #expect(queries.sorted()[170] <= 80)
            await desk.shutdown()
            #expect(panel.model.session.fileIndex.listing.entries.isEmpty)
            try await Task.sleep(for: .milliseconds(200))
            print(String(format: "进程占用（MiB）基线 %.1f / 采样峰值 %.1f / 关闭后 %.1f", baseline, peak, Self.memory()))
        }
    }

    static func memory() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : .nan
    }
}

extension ProjectWindows {
    @Test func combinedRegionsRestoreAndStayIndependent() async throws {
        try await withFixture { box in
            try await repository(box)
            let session = try await box.session()
            let (desk, projects) = make(box)
            var pane = ProjectPane(path: session.path, view: .files, directory: session.path + "/不存在")
            pane.terminalFraction = -1
            let id = desk.open(.project(pane))
            let panel = try #require(desk.content(id) as? ProjectPanel), model = panel.model
            let window = try #require(panel.view.window)
            window.layoutIfNeeded()
            #expect(panel.terminal == nil && model.arrangement == .single && model.terminalFraction == 0.18)
            #expect(projects.makeContent(PanelDescriptor(kind: .project(ProjectPane(path: session.path + "/不存在")))) == nil)
            model.showFile(session.path + "/a.txt")
            model.fileList.width = 181
            model.fileList.isOpen = true
            model.show(.log)
            model.gitList.width = 247
            model.gitList.isOpen = true
            #expect(model.fileList.isOpen && model.fileList.width == 181)
            panel.views?.arrange(.contentTerminal)
            let terminal = try #require(panel.terminal)
            try await wait { terminal.currentDirectory == session.path }
            window.layoutIfNeeded()
            #expect(panel.container.visible == [.git, .terminal] && model.view == .git)
            let git = try #require(panel.container.regions[.git])
            #expect(window.makeFirstResponder(terminal.view))
            #expect(model.view == .terminal && model.previousRegion == .git)
            panel.focusEntered(git, byClick: true)
            #expect(model.view == .git && window.firstResponder === git)
            let commands = ProjectCommands(coordinator: projects)
            commands.previousRegion(nil)
            #expect(window.firstResponder === terminal.view)
            commands.showFiles(nil)
            #expect(panel.container.visible == [.files, .terminal] && model.gitList.isOpen && model.gitList.width == 247)
            commands.showGit(nil)
            panel.container.divider.resize?((panel.view.bounds.height - 20) * 0.58)
            #expect(abs(model.terminalFraction - 0.42) < 0.001)
            commands.showTerminal(nil)
            let sibling = desk.openWindow(.project(ProjectPane(path: session.path, view: .files)))
            let other = try #require(desk.content(sibling) as? ProjectPanel)
            #expect(other.terminal == nil && other.model.arrangement == .single && other.model.session === session)
            other.model.togglePin()
            other.model.arrange(.contentTerminal)
            #expect(other.model.arrangement == .single && other.terminal == nil)
            await desk.shutdown()
            let (restored, _) = make(box)
            restored.restore()
            let reopened = try #require(restored.content(id) as? ProjectPanel)
            #expect(reopened.model.arrangement == .contentTerminal && reopened.model.view == .terminal)
            #expect(reopened.model.previousRegion == .git && reopened.container.visible == [.terminal, .git])
            #expect(abs(reopened.model.terminalFraction - 0.42) < 0.001 && reopened.model.file == session.path + "/a.txt")
            #expect(reopened.terminal !== terminal && (restored.content(sibling) as? ProjectPanel)?.terminal == nil)
            await restored.shutdown()
        }
    }

    /// 真实前台程序逐字回报序号、输入和 PTY 尺寸。隐藏时另一个区域收到的字母不能漏入终端。
    @Test func onePTYAcrossOneHundredRegionChanges() async throws {
        try await withFixture { box in
            let (desk, projects) = make(box)
            let commands = ProjectCommands(coordinator: projects)
            let id = desk.open(.project(ProjectPane(path: box.project.path)))
            let panel = try #require(desk.content(id) as? ProjectPanel), terminal = try #require(panel.terminal)
            let before = try #require(pid(panel))
            let session = terminal.session
            let firstWindow = try #require(desk.focusedWindow)
            desk.newTab(in: firstWindow)
            let other = desk.openWindow(.project(ProjectPane(path: box.project.path, view: .files)))
            desk.newTab(in: try #require(desk.focusedWindow))
            desk.reveal(id)
            try box.write("probe.pl", #"""
            $|=1;
            print "probe-started\n";
            while (sysread(STDIN, $c, 1)) { $i++; $s = qx(stty size); print "R$i:$c:$s"; }
            """#)
            session.send("stty -echo -icanon min 1; /usr/bin/perl probe.pl\n")
            try await wait { session.text.contains("probe-started") && session.foregroundProgram != nil }
            panel.model.arrange(.contentTerminal)
            let files = try #require(panel.container.regions[.files])
            let probe = KeyProbe()
            files.addSubview(probe)
            for i in 1...100 {
                let window = try #require(panel.view.window)
                window.setContentSize(NSSize(width: 980 + (i % 5) * 42, height: 680 + (i % 3) * 48))
                window.layoutIfNeeded()
                let ratio = 0.25 + Double(i % 5) * 0.05
                panel.container.divider.resize?((panel.view.bounds.height - 20) * (1 - ratio))
                window.layoutIfNeeded()
                let size = terminal.view.frame.size
                #expect(abs(size.height - (panel.view.bounds.height - 20) * ratio) <= 1)
                panel.container.divider.collapse?()
                window.layoutIfNeeded()
                #expect(terminal.view.isHidden && terminal.view.frame.size == size && panel.model.view == .files)
                #expect(panel.closeWarning?.contains("未显示") == true && window.firstResponder === files)
                #expect(window.makeFirstResponder(probe))
                window.sendEvent(try key("b", code: 11, window: window))
                #expect(probe.count == i)
                commands.previousRegion(nil)
                window.layoutIfNeeded()
                #expect(window.firstResponder === terminal.view && !terminal.view.isHidden && terminal.view.frame.size == size)
                let tabs = try #require(desk.layout.window(containing: id)?.tabs)
                let empty = try #require(tabs.first { $0.root == nil })
                desk.activateTab(empty.id)
                #expect(terminal.view.isHiddenOrHasHiddenAncestor && window.firstResponder !== terminal.view)
                desk.reveal(id)
                #expect(desk.move(id, to: .swap(target: other)))
                let next = try #require(panel.view.window)
                next.layoutIfNeeded()
                #expect(next !== window && next.firstResponder === terminal.view && panel.terminal === terminal && pid(panel) == before)
                let dimensions = session.view.terminalDimensions
                next.sendEvent(try key("a", code: 0, window: next))
                let marker = "R\(i):a:\(dimensions.rows) \(dimensions.cols)"
                try await wait { session.text.contains(marker) }
            }
            try await Task.sleep(for: .milliseconds(50))
            #expect(!session.text.contains("R101:") && !session.text.contains(":b:"))
            await desk.shutdown()
            #expect(pid(panel) == nil)
        }
    }

    private final class KeyProbe: NSView {
        var count = 0
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { if event.characters == "b" { count += 1 } }
    }

    private func key(_ text: String, code: UInt16, window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: text,
                                     charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }
}
