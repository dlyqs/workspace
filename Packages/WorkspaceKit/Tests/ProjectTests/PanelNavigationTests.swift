import AppKit
@testable import ProjectKit
import SSHKit
import TerminalKit
import Testing
@testable import WorkbenchKit
@testable import WorkspaceApp
import WorkspaceCore

extension OpenList {
    /// 原生窗口只在内存中排版。合成版本的项目与服务器均不包含用户信息。
    private func capture(_ window: NSWindow, name: String, appearance: NSAppearance.Name = .aqua) async throws {
        window.appearance = NSAppearance(named: appearance)
        let frame = try #require(window.contentView?.superview)
        for _ in 0..<4 {
            window.layoutIfNeeded()
            frame.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        if let path = ProcessInfo.processInfo.environment["WORKSPACE_NAVIGATION_RENDER_DIR"] {
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            let filename = name == "switcher" ? "switcher.png" : "phase5-\(name).png"
            try data.write(to: URL(fileURLWithPath: path).appendingPathComponent(filename))
        }
    }

    private func filter(_ palette: SearchPalette, by text: String) throws {
        let field = try #require(palette.panel?.initialFirstResponder as? NSTextField)
        field.stringValue = text
        palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    @Test func twelveTabsWithoutWakingSessions() async throws {
        try await withFixture { box in
            let a = box.root.appendingPathComponent("研发/示例项目"), b = box.root.appendingPathComponent("发布/示例项目")
            for root in [a, b] {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                for file in ["列表.swift", "详情.swift", "预览.swift"] {
                    try Data("// \(file)\n\nimport Foundation\n".utf8).write(to: root.appendingPathComponent(file))
                }
            }
            func files(_ root: URL, _ name: String) -> PanelDescriptor {
                PanelDescriptor(kind: .project(ProjectPane(path: root.path, view: .files, file: root.appendingPathComponent(name).path)))
            }
            let left = files(a, "列表.swift"), right = files(a, "详情.swift")
            let third = PanelDescriptor(kind: .project(ProjectPane(path: a.path)))
            let other = files(b, "列表.swift")
            let profile = SSHProfile(name: "示例构建机", host: "build.invalid", authentication: .agent)
            let server = PanelDescriptor(kind: .ssh(profileID: profile.id))
            let cold = PanelDescriptor(kind: .terminal(directory: nil))
            var layout = WorkspaceLayout()
            let windowID = layout.openWindow(cold)
            for name in ["文档", "本地测试", "日志", "调试", "设计", "集成", "归档"] {
                let tab = layout.addTab(in: windowID)!
                layout.renameTab(tab, to: name)
            }
            let sshTab = layout.addTab(server, in: windowID)!
            let otherTab = layout.addTab(other, in: windowID)!
            let run = layout.addTab(third, in: windowID)!
            layout.renameTab(run, to: "持续运行")
            let home = layout.addTab(left, in: windowID)!
            layout.insert(right, at: .right, of: left.id)
            layout.toggleZoom(left.id)
            let paths = AppPaths(root: box.root.appendingPathComponent("support"))
            try LayoutStore(paths: paths).save(layout)
            try SSHProfileStore(paths: paths).save([profile])
            let name = UUID().uuidString
            let preferences = UserDefaults(suiteName: name)!
            preferences.set(true, forKey: "window.tabs.horizontal")
            defer { preferences.removePersistentDomain(forName: name) }
            let app = App(box, offlineServer: profile, preferences: preferences), desk = app.workbench!
            let window = try #require(desk.window(windowID))
            let palette = SearchPalette(launcher: app.launcher)
            desk.describe = { kind in
                switch kind {
                case .ssh: profile.name
                case .terminal: "终端"
                default: "面板"
                }
            }
            desk.showTabs = { _ in _ = palette.make(tabsOnly: true) }
            let count = desk.contents.count
            #expect(count == 2 && app.tabs == 12)
            let homePanel = try #require(desk.content(left.id) as? ProjectPanel)
            try await wait { homePanel.model.file != nil }
            homePanel.model.previewFile(a.appendingPathComponent("预览.swift").path)
            let search = palette.make(), model = try #require(palette.model)
            model.query = ">没有这个操作"
            #expect(model.selected == nil && model.emptyTitle == "没有匹配的可用操作")
            model.query = "已打开 示例项目"
            #expect(model.items.count == 4)
            #expect(model.items.filter { $0.title == "研发/示例项目" }.count == 3)
            #expect(model.items.first?.action == .reveal(left.id))
            #expect(model.items.contains { $0.action == .reveal(other.id) && $0.title == "发布/示例项目" })
            #expect(model.items.contains { $0.action == .reveal(third.id) && $0.subtitle.contains("持续运行") })
            #expect(!model.items.contains { $0.subtitle.contains("预览.swift") })
            #expect(model.items.first?.subtitle.contains("列表.swift") == true)
            #expect(!search.isVisible)
            model.move(1)
            #expect(model.handle(#selector(NSResponder.cancelOperation(_:))))
            #expect(palette.panel == nil && desk.focusedPanel == left.id && homePanel.model.isPreviewing)
            homePanel.model.cancelPreview()
            desk.allTabs(nil)
            let tabs = try #require(palette.model)
            #expect(tabs.items.count == 12 && tabs.items.last?.note.contains("2 个面板") == true)
            tabs.query = "没有这个标签"
            #expect(tabs.selected == nil && tabs.emptyTitle == "没有匹配的标签页")
            tabs.query = "发布 列表"
            #expect(tabs.selected?.action == .tab(otherTab))
            palette.close()
            #expect(desk.contents.count == count && desk.content(cold.id) == nil && desk.content(server.id) == nil && desk.content(third.id) == nil)

            // 用本地进程退出模拟断线。无 ssh 命令、密钥或网络。
            desk.activateTab(sshTab)
            let ssh = try #require(desk.content(server.id) as? SSHPanel)
            #expect(ssh.session.state == .disconnected)
            #expect(desk.menu(for: server.id).item(withTitle: "连接") != nil)
            try #require(ssh.session.terminal.launch(LaunchSpec(executable: "/bin/sh", arguments: ["-c", "exit 1"])))
            desk.activateTab(run)
            try await wait { ssh.hasEnded }
            let disconnected = ssh.session.state
            var changes = 0
            let observer = ssh.session.onStateChange
            ssh.session.onStateChange = { changes += 1; observer?($0) }
            let running = try #require(desk.content(third.id) as? ProjectPanel)
            let terminal = try #require(running.terminal)
            let process = terminal.session.state
            #expect(terminal.session.isRunning && running.model.session === homePanel.model.session)
            let before = desk.layout.panels.map(\.id), instances = desk.contents.map(ObjectIdentifier.init)
            desk.activateTab(home)
            let header = try #require((homePanel.view.superview as? PanelView)?.header)
            #expect(header.zoomButton.title.contains("还原") && header.zoomButton.accessibilityLabel()?.contains("隐藏 1") == true)
            for width in [640, 1100] {
                window.setContentSize(NSSize(width: width, height: 700))
                try await capture(window, name: "tabs-\(width)")
                let bar = try #require(window.toolbar?.items.first?.view?.subviews.compactMap { $0 as? TabBar }.first)
                #expect(!bar.allButton.isHidden && bar.allButton.accessibilityLabel() == "全部标签")
                let active = try #require(bar.accessibilityChildren()?.compactMap { $0 as? NSView }.first { $0.accessibilityLabel() == "研发/示例项目" })
                let frame = active.convert(active.bounds, to: bar)
                #expect(frame.width >= 140 && frame.minX >= 0 && frame.maxX <= bar.allButton.frame.minX)
                #expect(active.subviews.contains { ($0 as? NSTextField)?.stringValue == "研发/示例项目" && !$0.isHidden })
                bar.allButton.performClick(nil)
                let all = try #require(palette.model)
                all.query = "中断"
                #expect(all.items.count == 1 && all.selected?.action == .tab(sshTab))
                #expect(all.selected?.subtitle.contains("示例构建机") == true)
                if width == 640 {
                    try filter(palette, by: "示例")
                    #expect(all.items.count == 4)
                    try await capture(try #require(palette.panel), name: "all")
                    try filter(palette, by: "中断")
                }
                #expect(all.handle(#selector(NSResponder.insertNewline(_:))))
                #expect(desk.focusedPanel == server.id && ssh.session.state == disconnected)
                desk.previousPanel(nil)
                #expect(desk.focusedPanel == left.id)
            }
            let opened = palette.make()
            try filter(palette, by: "已打开")
            try await capture(opened, name: "opened")
            palette.close()
            let input = window.firstResponder
            let menu = desk.menu(for: server.id)
            #expect(menu.item(withTitle: "重新连接") != nil)
            #expect(menu.items.contains { $0.title.contains("退出码 1") && $0.title.contains("终端输出") })
            #expect(window.firstResponder === input && ssh.session.state == disconnected)
            let history = homePanel.model.history.current, previous = homePanel.model.previousRegion
            for _ in 0..<30 {
                let model = OpenListModel(launcher: app.launcher, isSearch: true)
                model.query = "已打开 研发 详情.swift"
                try #require(model.selected?.action == .reveal(right.id))
                model.open(try #require(model.selected))
                #expect(desk.focusedPanel == right.id && desk.layout.tab(home)?.zoomed == right.id)
                model.query = "已打开 持续运行"
                model.open(try #require(model.selected))
                #expect(desk.focusedPanel == third.id && running.terminal === terminal && terminal.session.state == process)
                model.query = "已打开 示例构建机"
                #expect(model.hint.contains("不发起连接"))
                model.open(try #require(model.selected), inNewTab: true)
                #expect(desk.focusedPanel == server.id && ssh.session.state == disconnected)
                desk.previousPanel(nil)
                #expect(desk.focusedPanel == third.id)
                desk.previousPanel(nil)
                #expect(desk.focusedPanel == server.id)
                desk.reveal(left.id)
                #expect(homePanel.model.view == .files && homePanel.model.previousRegion == previous && homePanel.model.history.current == history)
            }
            await Task.yield()
            #expect(changes == 0 && desk.layout.panels.map(\.id) == before && app.tabs == 12)
            #expect(desk.contents.map(ObjectIdentifier.init) == instances && desk.content(cold.id) == nil && desk.content(other.id) == nil)
            #expect(terminal.session.state == process && ssh.session.state == disconnected)
            await desk.shutdown()
        }
    }
}

extension OpenList {
    @Test func navigationUsesMenuValidationAndWindowHistory() async throws {
        try await withFixture { box in
            let app = App(box), desk = app.workbench!
            let commands = ProjectCommands(coordinator: app.projects)
            let menu = MainMenu.make(workbench: desk, projects: commands)
            app.launcher.navigationMenu = menu
            let first = try #require(desk.focusedPanel)
            let start = OpenListModel(launcher: app.launcher, isSearch: true)
            start.query = ">"
            #expect(!start.items.isEmpty)
            #expect(!start.items.contains { $0.title.contains("回到上一个") || $0.title.contains("放大") })
            let second = desk.open(.accounts)
            let remote = desk.openWindow(.blank)
            let main = desk.layout.windows[0].id
            // 另一个系统窗口的最近面板不进入本窗口的切回链。
            desk.windowBecameKey(main)
            let model = OpenListModel(launcher: app.launcher, isSearch: true)
            let opened = model.items.filter { $0.section == .opened }
            #expect(opened.map(\.action) == [.reveal(second), .reveal(first), .reveal(remote)])
            let panelCount = desk.layout.panels.count
            model.query = ">"
            #expect(model.items.allSatisfy { $0.section == .navigation })
            for text in ["分屏", "连接", "新建", "关闭", "推送", "拉取", "提交", "获取", "删除", "刷新", "终端"] {
                model.query = ">" + text
                #expect(model.items.isEmpty, "\(text) 不属于安全导航")
            }
            model.query = "> 上一个面板"
            #expect(model.selected?.note == "⌥⌘P")
            #expect(model.handle(#selector(NSResponder.insertNewline(_:))))
            #expect(desk.focusedPanel == first && desk.focusedWindow == main)
            model.query = ">放大"
            #expect(model.selected?.note == "⇧⌘↩")
            model.open(try #require(model.selected))
            #expect(desk.layout.window(main)?.active.zoomed == first)
            model.query = ">还原"
            let restore = try #require(model.selected)
            #expect(restore.title.contains("隐藏 1"))
            model.open(restore)
            #expect(desk.layout.window(main)?.active.zoomed == nil)
            #expect(desk.layout.panels.count == panelCount)
            let previous = try #require(app.launcher.navigationItems().first { $0.note == "⌥⌘P" })
            desk.close(second)
            model.open(previous)
            #expect(desk.focusedWindow == main && desk.focusedPanel == first)
            #expect(!app.launcher.navigationItems().contains { $0.note == "⌥⌘P" })
            model.open(try #require(opened.last))
            #expect(desk.focusedPanel == remote && desk.focusedWindow != main)
            await desk.shutdown()
        }
    }

    @Test func advertisedDestinationsMatchPlacement() async throws {
        try await withFixture { box in
            let app = App(box), desk = app.workbench!
            let window = try #require(desk.window(desk.layout.windows[0].id))
            let original = try #require(desk.focusedPanel)
            for (width, height, normal, compact) in [(1100, 700, "右侧", "右侧"), (540, 840, "下方", "下方"),
                                                      (700, 460, "新标签页", "右侧"), (450, 340, "新标签页", "新标签页")] {
                window.setContentSize(NSSize(width: width, height: height))
                let model = OpenListModel(launcher: app.launcher, isSearch: true)
                model.query = "账号总览"
                #expect(model.hint.contains(normal))
                let item = NSMenuItem(title: "", action: #selector(WorkbenchController.newPanel(_:)), keyEquivalent: "")
                #expect(desk.validateMenuItem(item) && item.title.contains(compact))
                for (blank, side) in [(false, normal), (true, compact)] {
                    if blank { desk.newPanel(nil) } else { model.open(try #require(model.selected)) }
                    let added = try #require(desk.focusedPanel)
                    #expect(added != original)
                    if side == "新标签页" {
                        #expect(app.tabs == 2 && desk.layout.windows[0].active.panels.count == 1)
                    } else {
                        let root = desk.layout.windows[0].active.root
                        guard case let .split(split) = root else { Issue.record("缺少预告的分屏"); break }
                        #expect(split.axis == (side == "右侧" ? SplitAxis.horizontal : .vertical))
                        #expect(root?.panels.map(\.id) == [original, added])
                    }
                    if blank {
                        #expect(desk.destination() == "当前空白面板")
                    } else {
                        let pick = OpenListModel(launcher: app.launcher, isSearch: true)
                        pick.query = "账号总览"
                        #expect(pick.hint.contains("已有账号总览"))
                    }
                    desk.close(added)
                    #expect(desk.focusedPanel == original && app.tabs == 1)
                }
            }
            await desk.shutdown()
        }
    }
}


extension OpenList {
    @Test func switcherPreservesTheOriginAndRejectsClosedTargets() async throws {
        try await withFixture { box in
            try box.write("Sources/Route.swift", "one\ntwo\nthree\nfour\n")
            let app = App(box), desk = app.workbench!, palette = SearchPalette(launcher: app.launcher)
            let origin = try #require(desk.focusedPanel)
            let main = try #require(desk.focusedWindow)
            let window = try #require(desk.window(main))
            let terminal = try #require(desk.content(origin) as? TerminalPanel)
            let before = terminal.session.state
            let file = desk.open(.project(ProjectPane(path: box.project.path, view: .files)), inNewTab: true)
            let project = try #require(desk.content(file) as? ProjectPanel)
            project.model.showFile(box.project.appendingPathComponent("Sources/Route.swift").path)
            let viewer = try #require(project.model.viewer)
            await viewer.finishLoading()
            viewer.scrolled(3)
            let fileTab = try #require(desk.layout.tab(containing: file)?.id)
            let name = String(repeating: "同名的长标签", count: 12)
            desk.renameTab(fileTab, to: name)
            let other = desk.openWindow(.terminal(directory: box.project.path))
            let otherWindow = try #require(desk.focusedWindow)
            let otherTerminal = try #require(desk.content(other) as? TerminalPanel)
            desk.renameTab(try #require(desk.layout.tab(containing: other)?.id), to: name)
            desk.reveal(origin)
            let history = desk.recentPanels, input = window.firstResponder
            let ready = palette.make(), model = try #require(palette.model)
            let opened = model.items.filter { $0.section == .opened }
            #expect(opened.map(\.action) == [.reveal(origin), .reveal(file), .reveal(other)])
            #expect(opened[0].heading == opened[1].heading && opened[2].heading.contains("其他窗口"))
            #expect(opened[1].subtitle.contains("Sources/Route.swift:3") && opened[2].subtitle.contains(box.project.lastPathComponent))
            #expect(model.selected?.action == .reveal(file))
            let field = try #require(ready.initialFirstResponder as? NSTextField)
            try #require(ready.makeFirstResponder(field))
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.setMarkedText("候选", selectedRange: NSRange(location: 0, length: 2), replacementRange: NSRange(location: NSNotFound, length: 0))
            try #require(editor.hasMarkedText())
            for key in [#selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:))] {
                #expect(!palette.control(field, textView: editor, doCommandBy: key))
            }
            #expect(palette.panel === ready && desk.focusedPanel == origin)
            editor.unmarkText()
            try filter(palette, by: "")
            #expect(model.selected?.action == .reveal(file))
            for _ in 0..<40 { model.move(1); model.move(-1) }
            try filter(palette, by: "其他窗口 同名")
            #expect(model.selected?.action == .reveal(other) && model.hint.contains("其他窗口"))
            #expect(model.handle(#selector(NSResponder.cancelOperation(_:))))
            #expect(palette.panel == nil && desk.focusedWindow == main && window.firstResponder === input)
            #expect(desk.recentPanels == history && terminal.session.state == before && viewer.currentLine == 3)

            _ = palette.make()
            let confirmed = try #require(palette.model)
            confirmed.query = "其他窗口"
            #expect(confirmed.handle(#selector(NSResponder.insertNewline(_:))))
            #expect(desk.focusedWindow == otherWindow && desk.focusedPanel == other)
            #expect(desk.window(otherWindow)?.firstResponder === otherTerminal.view)
            #expect(desk.previousPanelID == nil)
            desk.reveal(origin)
            let stale = palette.make()
            let selection = try #require(palette.model)
            try #require(selection.selected?.action == .reveal(file))
            desk.closeTab(fileTab)
            #expect(selection.handle(#selector(NSResponder.insertNewline(_:))))
            #expect(selection.hint.contains("已关闭") && palette.panel === stale && desk.focusedPanel == origin)
            selection.move(-1)
            #expect(selection.problem == nil && selection.selected?.action == .reveal(origin))
            palette.close()
            desk.previousPanel(nil)
            #expect(desk.focusedPanel == origin && desk.recentPanels == [origin, other])
            #expect(window.firstResponder === terminal.view && terminal.session.state == before)
            let staleTabs = palette.make(tabsOnly: true)
            let tabs = try #require(palette.model)
            desk.closeTab(try #require(desk.layout.tab(containing: origin)?.id))
            #expect(tabs.handle(#selector(NSResponder.insertNewline(_:))))
            #expect(tabs.problem?.contains("标签页已关闭") == true && palette.panel === staleTabs && desk.focusedPanel == other)
            palette.close()
            await desk.shutdown()
        }
    }

    @Test func sidebarActionsFollowTheNamedPanelAndRestoreTheSplit() async throws {
        try await withFixture { box in
            let app = App(box), desk = app.workbench!
            let first = try #require(desk.focusedPanel), main = try #require(desk.focusedWindow)
            let window = try #require(desk.window(main)), surface = try #require(desk.surface(main))
            window.setContentSize(NSSize(width: 1100, height: 800))
            window.layoutIfNeeded()
            let second = desk.open(.project(ProjectPane(path: box.project.path, view: .files)))
            let project = try #require(desk.content(second) as? ProjectPanel)
            let home = try #require(desk.layout.tab(containing: first))
            try #require(home.panels.count == 2)
            desk.toggleZoom(nil)
            let remote = desk.open(.accounts, inNewTab: true)
            let choices = desk.menu(for: second)
            #expect(desk.focusedPanel == remote && project.terminal == nil)
            let regions = try #require(choices.item(withTitle: "切换区域")?.submenu)
            let terminalItem = regions.indexOfItem(withTitle: "终端")
            try #require(terminalItem >= 0)
            regions.performActionForItem(at: terminalItem)
            let terminal = try #require(project.terminal)
            #expect(desk.focusedPanel == second && project.model.view == .terminal && app.projects.current === project.model)
            #expect(window.firstResponder === terminal.view && desk.layout.tab(home.id)?.zoomed == second)
            let header = try #require((window.toolbar?.items.first?.view as? WindowBar)?.header)
            #expect(header.panelID == second)
            desk.toggleSidebar(nil)
            window.layoutIfNeeded()
            try #require(surface.overlay)
            let sidebar = surface.sidebar
            @MainActor func row(_ y: CGFloat) throws -> NSView {
                let point = sidebar.convert(NSPoint(x: 58, y: y), to: sidebar.superview)
                return try #require(sidebar.hitTest(point))
            }
            @MainActor func click(_ view: NSView) throws {
                let point = view.convert(NSPoint(x: 36, y: 16), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 1,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                    if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
                }
            }
            let hidden = try row(44 + NavigationMetrics.row + 16)
            try #require(hidden.accessibilityLabel()?.contains("切换放大") == true)
            try click(hidden)
            window.layoutIfNeeded()
            #expect(!surface.overlay && desk.focusedPanel == first && desk.layout.tab(home.id)?.zoomed == first)
            #expect(project.view.isHiddenOrHasHiddenAncestor && window.firstResponder === desk.content(first)?.view)
            #expect(header.window != nil && (window.toolbar?.items.first?.view as? WindowBar)?.header.panelID == first)
            desk.toggleZoom(nil)
            #expect(desk.layout.tab(home.id)?.root == home.root && !project.view.isHiddenOrHasHiddenAncestor)
            desk.reveal(remote)
            desk.toggleSidebar(nil)
            window.layoutIfNeeded()
            let parent = try row(60)
            let toggle = try #require(parent.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "收起面板" })
            toggle.performClick(nil)
            window.layoutIfNeeded()
            #expect(surface.overlay && desk.focusedPanel == remote)
            try click(parent)
            #expect(desk.focusedPanel == first && !surface.overlay)
            for _ in 0..<30 {
                for id in [second, remote, first] {
                    desk.reveal(id)
                    try #require(desk.focusedPanel == id && desk.layout.window(main)?.active.visible?.contains(id) == true)
                }
            }
            #expect(desk.recentPanels == [first, remote, second])
            desk.close(first)
            #expect(desk.focusedPanel == remote)
            desk.close(remote)
            #expect(desk.focusedPanel == second && window.firstResponder === terminal.view)
            await desk.shutdown()
        }
    }
}

extension OpenList {
    @Test func longTabNamesAndNumbersKeepDistinctDestinations() async throws {
        try await withFixture { box in
            let draft = box.root.appendingPathComponent("研发/Atlas"), release = box.root.appendingPathComponent("发布/Atlas")
            for folder in [draft, release] {
                for path in ["Sources/Route.swift", "Tests/Route.swift", "Docs/README.md"] {
                    let file = folder.appendingPathComponent(path)
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data("entry\nroute\nreturn\n".utf8).write(to: file)
                }
            }
            func files(_ folder: URL, _ relative: String) -> PanelDescriptor {
                PanelDescriptor(kind: .project(ProjectPane(path: folder.path, view: .files, file: folder.appendingPathComponent(relative).path)))
            }
            let first = files(draft, "Sources/Route.swift"), second = files(draft, "Tests/Route.swift")
            let third = files(draft, "Docs/README.md"), fourth = files(release, "Sources/Route.swift")
            var layout = WorkspaceLayout()
            let main = layout.openWindow(first)
            let home = layout.windows[0].activeTab
            layout.insert(second, at: .right, of: first.id)
            layout.insert(third, at: .bottom, of: first.id)
            layout.insert(fourth, at: .bottom, of: second.id)
            layout.renameTab(home, to: "路线审阅")
            layout.toggleZoom(first.id)
            for index in 2...12 {
                let tab = layout.addTab(files(draft, "Docs/README.md"), in: main)!
                layout.renameTab(tab, to: index < 8 ? "文档" : String(repeating: "很长的同名标签", count: 12))
            }
            layout.activateTab(home)
            let other = files(release, "Tests/Route.swift")
            layout.openWindow(other)
            try LayoutStore(paths: AppPaths(root: box.root.appendingPathComponent("support"))).save(layout)
            let app = App(box), desk = app.workbench!, palette = SearchPalette(launcher: app.launcher)
            desk.reveal(second.id)
            desk.reveal(first.id)
            let original = desk.layout.window(main)?.active.root
            let history = desk.recentPanels
            let names = app.launcher.tabItems()
            #expect(names.count == 12 && Set(names.map(\.action)).count == 12)
            let panel = palette.make()
            let model = try #require(palette.model)
            #expect(model.selected?.action == .reveal(second.id) && model.hint.contains("放大此面板"))
            try filter(palette, by: "Route.swift")
            #expect(model.items.count == 4 && model.items.last?.action == .reveal(other.id))
            model.move(1)
            try await capture(panel, name: "switcher", appearance: .darkAqua)
            #expect(desk.contents.count == 5 && history == desk.recentPanels && desk.focusedPanel == first.id)
            #expect(model.handle(#selector(NSResponder.insertNewline(_:))))
            #expect(desk.layout.tab(home)?.zoomed == second.id)
            desk.toggleZoom(nil)
            #expect(desk.layout.tab(home)?.visible == original)
            let item = NSMenuItem(title: "", action: #selector(WorkbenchController.selectTab(_:)), keyEquivalent: "")
            for number in [9, 8, 1, 2, 3, 4, 5, 6, 7, 9, 1] {
                item.tag = number
                try #require(desk.validateMenuItem(item))
                desk.selectTab(item)
                let expected = layout.windows[0].tabs[number == 9 ? 11 : number - 1].id
                #expect(desk.layout.window(main)?.activeTab == expected)
            }
            #expect(desk.focusedPanel == second.id)
            #expect(desk.layout.window(main)?.tabs.map(\.id) == layout.windows[0].tabs.map(\.id))
            await desk.shutdown()
        }
    }
}
