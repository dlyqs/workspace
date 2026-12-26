import AppKit
@testable import ProjectKit
import Testing
@testable import WorkbenchKit
@testable import WorkspaceApp
import WorkspaceCore

extension OpenList {
    @MainActor private func atlas(_ box: Fixture) async throws -> ProjectSession {
        try await box.git("init", "-q")
        let route = """
        struct Route {
            let origin: Point
            let stops: [Point]

            var distance: Double {
                calculateDistance()
            }

            var destination: Point {
                stops.last ?? origin
            }

            func calculateDistance() -> Double {
                let start = origin
                return length(from: start, loop: false)
            }
        }

        """
        try box.write("Sources/Route.swift", route)
        try box.write("Tests/RouteTests.swift", "let expected = 1\n")
        try box.write("README.md", "# Atlas\n\nRoute planner")
        try await box.commit("路线")
        try await box.git("switch", "-qc", "feat/routes")
        try box.write("Sources/Route.swift", route.replacing("[Point]", with: "[RouteStop]\n    let isLoop: Bool").replacing("loop: false", with: "loop: isLoop"))
        try box.write("Tests/RouteTests.swift", "let expected = 2\n")
        try box.write("Docs/Routes.md", "# Routes\n")
        try await box.git("add", "Docs/Routes.md")
        return try await box.session()
    }

    /// 对照用同一份测试，基线只需加测试夹具。无界面，输出目录必须由调用方显式提供。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKSPACE_UI_REVIEW"] != nil))
    func reviewSurfaces() async throws {
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["WORKSPACE_UI_REVIEW"]!)
        for scene in ["empty", "recent", "terminal", "triple", "review"] {
            let box = try await Fixture(projectName: "Atlas")
            defer { try? FileManager.default.removeItem(at: box.root) }
            let harbor = box.root.appendingPathComponent("Harbor")
            try FileManager.default.createDirectory(at: harbor, withIntermediateDirectories: true)
            var layout = WorkspaceLayout()
            let isReview = scene == "review" || scene == "triple"
            var session: ProjectSession?
            if scene == "recent" {
                for url in [harbor, box.project] { _ = box.library.open(url.path) }
            } else if isReview {
                session = try await atlas(box)
                var pane = ProjectPane(path: box.project.path, view: .git, file: box.project.path + "/README.md")
                pane.arrangement = scene == "triple" ? .comparisonTerminal : .contentTerminal
                let id = layout.openWindow(PanelDescriptor(kind: .project(pane)))
                layout.addTab(PanelDescriptor(kind: .project(ProjectPane(path: harbor.path))), in: id)
                layout.activateTab(layout.windows[0].tabs[0].id)
            } else if scene == "terminal" { layout.openWindow(PanelDescriptor(kind: .terminal(directory: harbor.path))) }
            if !layout.windows.isEmpty { try LayoutStore(paths: AppPaths(root: box.root.appendingPathComponent("support"))).save(layout) }
            let app = App(box), desk = app.workbench!
            let window = try #require(desk.focusedWindow.flatMap(desk.window))
            window.appearance = NSAppearance(named: .aqua)
            window.setContentSize(NSSize(width: 1280, height: 800))
            window.layoutIfNeeded()
            let frame = try #require(window.contentView?.superview)
            if let session {
                let panel = try #require(app.projects.current)
                let change = try #require(session.status?.changes.first { $0.path == "Sources/Route.swift" })
                panel.show(change)
                try await wait { if case .text = panel.changes.state { true } else { false } }
                try #require(session.status?.changes.count == 3)
            }
            let terminal = desk.contents.compactMap { ($0 as? TerminalPanel) ?? ($0 as? ProjectPanel)?.terminal }.first
            if let terminal {
                terminal.session.send("PS1='› '; clear; echo 'Ready'\n")
                try await wait { terminal.session.text.contains("Ready") && terminal.session.text.contains("› ") }
            }
            for width in [1280, 1100, 640, 884, 1440] {
                window.setContentSize(NSSize(width: width, height: 800))
                for _ in 0..<4 {
                    window.layoutIfNeeded()
                    frame.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(28))
                }
                let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
                frame.cacheDisplay(in: frame.bounds, to: bitmap)
                let data = try #require(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: output.appendingPathComponent("\(scene)-\(width).png"))
            }
            if scene == "review" {
                let atlasID = try #require(desk.focusedPanel)
                let harborID = layout.windows[0].tabs[1].panels[0].id
                desk.reveal(harborID)
                let harbor = try #require(desk.content(harborID) as? ProjectPanel)
                let shell = try #require(harbor.terminal)
                shell.session.send("echo RUN$((6*7)); sleep 300\n")
                try await wait { shell.session.text.contains("RUN42") && shell.session.foregroundProgram == "sleep" }
                shell.session.send("echo KEEP")
                let pid = shell.session.state
                var times = [Double](), paints = [Double]()
                for i in 0..<102 {
                    let start = ContinuousClock.now
                    if i.isMultiple(of: 2) { desk.reveal(atlasID) } else { desk.previousPanel(nil) }
                    window.layoutIfNeeded()
                    let expected = i.isMultiple(of: 2) ? atlasID : harborID
                    let responder = window.firstResponder as? NSView
                    let target = try #require(desk.content(expected))
                    times.append((ContinuousClock.now - start) / .milliseconds(1))
                    try #require(desk.focusedPanel == expected && responder?.isDescendant(of: target.focusView) == true)
                    try #require(shell.session.state == pid && shell === harbor.terminal)
                    let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
                    frame.cacheDisplay(in: frame.bounds, to: bitmap)
                    paints.append((ContinuousClock.now - start) / .milliseconds(1))
                    try await Task.sleep(for: .milliseconds(10))
                }
                for (name, all) in [("layout", times), ("bitmap", paints)] {
                    let hot = all.dropFirst(2).sorted()
                    print("UI", name, "ms first", all[0], "n=100 P50 P95 max", hot[49], hot[94], hot[99])
                }
                #expect(shell.session.foregroundProgram == "sleep" && shell.session.text.contains("KEEP"))
            }
            await desk.shutdown()
        }
    }
}

extension OpenList {
    @Test func sidebarRespectsDisplaySettingsAndRapidChanges() async throws {
        let fade = try #require(WorkbenchSurface.sidebarFade(reduceMotion: false, reduceTransparency: false))
        #expect(fade.keyPath == "opacity" && fade.duration == 0.13)
        #expect(WorkbenchSurface.sidebarFade(reduceMotion: true, reduceTransparency: false) == nil)
        #expect(WorkbenchSurface.sidebarFade(reduceMotion: false, reduceTransparency: true) == nil)
        try await withFixture { box in
            let app = App(box), desk = app.workbench!
            let id = try #require(desk.focusedWindow)
            let surface = try #require(desk.surface(id))
            let window = try #require(desk.window(id))
            let origin = desk.focusedPanel
            window.setContentSize(NSSize(width: 640, height: 640))
            window.layoutIfNeeded()
            let focus = window.firstResponder
            let tiles = surface.tiles.frame
            let bar = try #require(window.toolbar?.items.first?.view as? WindowBar)
            var samples = [Double]()
            for i in 0..<100 {
                let visible = i.isMultiple(of: 2)
                let start = ContinuousClock.now
                desk.toggleSidebar(nil)
                samples.append((ContinuousClock.now - start) / .milliseconds(1))
                try #require(surface.overlay == visible && surface.sidebar.isHidden != visible)
                try #require(surface.tiles.frame == tiles && window.firstResponder === focus && desk.focusedPanel == origin)
                #expect(bar.sidebar.accessibilityLabel() == (visible ? "收起窗口侧栏" : "显示窗口侧栏"))
            }
            #expect(surface.sidebar.layer?.animation(forKey: "show") == nil)
            let sorted = samples.sorted()
            print("OVERLAY n=100 first=\(samples[0]) p50=\(sorted[49]) p95=\(sorted[94]) max=\(sorted[99])")
            await desk.shutdown()
        }
    }

    @Test func startReusesTerminalAndRespectsLaunchIntent() async throws {
        let name = "WorkspaceTests.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        try await withFixture { box in
            try box.write("README.md", "# 项目\n")
            let app = App(box, preferences: preferences), desk = app.workbench!
            let surface = try #require(desk.focusedWindow.flatMap(desk.surface))
            let terminal = try #require(desk.focusedPanel.flatMap(desk.content) as? TerminalPanel)
            let window = try #require(terminal.view.window)
            window.layoutIfNeeded()
            let process = terminal.session.state
            #expect(surface.start != nil && desk.contents.count == 1 && window.firstResponder === terminal.view)
            #expect(box.library.records.isEmpty)
            let start = StartModel(launcher: app.launcher)
            #expect(!start.open(box.root.path + "/已移走") && start.missing != nil)
            #expect(desk.contents.count == 1 && box.library.records.isEmpty)
            desk.hideStart()
            window.layoutIfNeeded()
            #expect(surface.start == nil && terminal.session.state == process && window.firstResponder === terminal.view)
            #expect(start.open(box.project.path))
            let panel = try #require(desk.focusedPanel.flatMap(desk.content) as? ProjectPanel)
            try await wait { panel.model.session.isLoaded && !panel.model.session.tree.rows.isEmpty }
            #expect(panel.model.view == .files && panel.terminal == nil && panel.model.viewer == nil)
            #expect(app.tabs == 2 && desk.contents.first === terminal)
            #expect(desk.projectBadge?(desk.focusedPanel!)?.detail == "没有 Git 仓库")
            desk.previousPanel(nil)
            #expect(window.firstResponder === terminal.view && terminal.session.state == process)
            await desk.shutdown()
        }
        for explicit in [false, true] {
            try await withFixture { box in
                if explicit { preferences.removeObject(forKey: "window.start.hidden") }
                let app = App(box, preferences: preferences, allowStart: !explicit), desk = app.workbench!
                #expect(desk.focusedWindow.flatMap(desk.surface)?.start == nil)
                #expect(desk.contents.count == 1)
                await desk.shutdown()
            }
        }
    }

    @Test func badgeOpensRealChangeAndReturnsToLiveInput() async throws {
        let box = try await Fixture(projectName: "Atlas")
        defer { try? FileManager.default.removeItem(at: box.root) }
        let session = try await atlas(box)
        let app = App(box), desk = app.workbench!
        let terminal = try #require(desk.focusedPanel.flatMap(desk.content) as? TerminalPanel)
        let origin = try #require(desk.focusedPanel)
        let window = try #require(terminal.view.window)
        let surface = try #require(desk.focusedWindow.flatMap(desk.surface))
        let before = terminal.session.state
        terminal.session.send("stty -echo; echo START$((6*7)); IFS= read -r line; echo RESULT-$line; stty echo\n")
        try await wait { terminal.session.text.contains("START42") }
        terminal.session.send("split-")
        let id = desk.open(.project(ProjectPane(path: session.path, view: .files)), inNewTab: true)
        let project = try #require(desk.content(id) as? ProjectPanel)
        let model = project.model
        try await wait { desk.projectBadge?(id)?.label == "3" }
        session.commit.message = "保留草稿"
        let included = session.commit.selection
        #expect(included.map(\.path) == ["Docs/Routes.md"])
        desk.previousPanel(nil)
        @MainActor func resize(_ width: CGFloat) {
            window.setContentSize(NSSize(width: width, height: 800))
            window.layoutIfNeeded()
        }
        resize(1280)
        #expect(surface.pinned && surface.sidebar.bounds.width == 212 && surface.tiles.bounds.width == 1068)
        for width in [1100, 640] {
            resize(CGFloat(width))
            #expect(!surface.pinned && surface.sidebar.isHidden)
            desk.toggleSidebar(nil)
            #expect(surface.overlay && !surface.sidebar.isHidden && surface.tiles.bounds.width == CGFloat(width))
            desk.toggleSidebar(nil)
        }
        resize(1188)
        #expect(!surface.pinned)
        resize(1280)
        desk.openChanges?(id)
        try await wait { if case .text = model.changes.state { true } else { false } }
        #expect(model.changes.change?.path == "Sources/Route.swift" && model.view == .git && model.section == .changes)
        #expect(window.firstResponder === project.focusView && model.previousRegion == .files)
        let down = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                                                  windowNumber: 0, context: nil, characters: "\u{f701}", charactersIgnoringModifiers: "\u{f701}",
                                                  isARepeat: false, keyCode: 125))
        window.firstResponder?.keyDown(with: down)
        #expect(model.changes.change?.path == "Tests/RouteTests.swift")
        window.firstResponder?.keyDown(with: down)
        #expect(model.changes.change?.path == "Docs/Routes.md")
        model.showsCommitForm = true
        desk.previousPanel(nil)
        let bar = try #require(window.toolbar?.items.first?.view as? WindowBar)
        for _ in 0..<100 {
            desk.openChanges?(id)
            try #require(desk.focusedPanel == id && window.firstResponder === project.focusView)
            try #require(bar.header.panelID == id && !bar.header.isHidden)
            try #require(model.changes.change?.path == "Docs/Routes.md" && !model.showsCommitForm)
            desk.previousPanel(nil)
            try #require(desk.focusedPanel == origin && window.firstResponder === terminal.view)
            try #require(bar.header.panelID == origin && !bar.header.isHidden)
            try #require(terminal.session.state == before && desk.contents.count == 2 && project.terminal == nil)
        }
        let client = try #require(window.firstResponder as? NSTextInputClient)
        client.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
        terminal.session.send("\n")
        try await wait { terminal.session.text.contains("RESULT-split-X") }
        #expect(session.commit.message == "保留草稿" && session.commit.selection == included)
        try box.write("Docs/Routes.md", "# 初稿\n")
        try await wait { session.status?.changes.count == 4 && desk.projectBadge?(id)?.label == "3" }
        model.select(.files)
        model.togglePin()
        #expect(desk.projectBadge?(id)?.detail.contains("新标签页") == true)
        desk.openChanges?(id)
        #expect(app.tabs == 3 && model.view == .files && app.projects.current?.view == .git)
        #expect(bar.header.panelID == desk.focusedPanel && bar.header.panelID != id)
        #expect(bar.subviews.compactMap { $0 as? PanelHeader }.count == 1 && !bar.header.isHidden)
        let other = try #require(desk.focusedPanel)
        // 从终端打开固定项目对应的新标签，接着才是两个项目面板之间的首次往返。
        let initialHeader = bar.header
        desk.reveal(id)
        #expect(bar.header.panelID == id && bar.header === initialHeader && !initialHeader.isHidden)
        desk.reveal(other)
        let otherHeader = bar.header
        #expect(otherHeader.panelID == other && initialHeader.isHidden && !otherHeader.isHidden)
        desk.reveal(id)
        #expect(bar.header === initialHeader && !initialHeader.isHidden && otherHeader.isHidden)
        desk.reveal(other)
        #expect(bar.header === otherHeader && !otherHeader.isHidden && initialHeader.isHidden)
        #expect(bar.subviews.compactMap { $0 as? PanelHeader }.count == 2)
        await desk.shutdown()
    }
}

extension OpenList {
    @Test func badgesDistinguishUnloadedUntrustedCleanAndRemovedRepositories() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("Route.swift", "let step = 0\n")
            try await box.commit("initial")
            let atlas = PanelDescriptor(kind: .project(ProjectPane(path: box.project.path, view: .files)))
            var layout = WorkspaceLayout()
            let windowID = layout.openWindow(atlas)
            layout.addTab(PanelDescriptor(kind: .terminal(directory: nil)), in: windowID)
            try LayoutStore(paths: AppPaths(root: box.root.appendingPathComponent("support"))).save(layout)
            let app = App(box), desk = app.workbench!
            defer { withExtendedLifetime(app) {} }
            let window = try #require(desk.window(windowID))
            window.setContentSize(NSSize(width: 1280, height: 800))
            window.layoutIfNeeded()
            #expect(desk.content(atlas.id) == nil && desk.projectBadge?(atlas.id)?.symbol == "questionmark.circle")
            #expect(desk.surface(windowID)?.start == nil)
            desk.reveal(atlas.id)
            let model = try #require(app.projects.current)
            let session = model.session
            try await wait { session.isLoaded }
            #expect(session.status == nil && desk.projectBadge?(atlas.id)?.symbol == "lock")
            desk.openChanges?(atlas.id)
            #expect(!session.isTrusted && model.view == .files)
            session.trust()
            try await wait { desk.projectBadge?(atlas.id)?.label == "干净" }
            #expect(model.view == .files)
            try box.write("Route.swift", "let step = 1\n")
            try await wait { desk.projectBadge?(atlas.id)?.label == "1" }
            let sidebar = try #require(desk.surface(windowID)?.sidebar)
            @MainActor func badge(_ root: NSView) -> NSButton? {
                if let button = root as? NSButton, button.toolTip?.contains("1 个文件有变更") == true { return button }
                for child in root.subviews {
                    if let result = badge(child) { return result }
                }
                return nil
            }
            try await wait { window.layoutIfNeeded(); return badge(sidebar) != nil }
            let button = try #require(badge(sidebar))
            #expect(!button.isHiddenOrHasHiddenAncestor && button.isEnabled)
            #expect(button.sendAction(button.action, to: button.target))
            try await wait { if case .text = model.changes.state { true } else { false } }
            #expect(model.view == .git && model.changes.change?.path == "Route.swift")
            try box.write("Route.swift", "let step = 0\n")
            try await wait { desk.projectBadge?(atlas.id)?.label == "干净" }
            desk.openChanges?(atlas.id)
            #expect(model.changes.change == nil && model.selectedChange == nil)
            try FileManager.default.removeItem(at: box.project.appendingPathComponent(".git"))
            try await wait { session.repository == nil && desk.projectBadge?(atlas.id)?.warning == true }
            #expect(desk.projectBadge?(atlas.id)?.actionable == false)
            await desk.shutdown()
        }
    }
}
