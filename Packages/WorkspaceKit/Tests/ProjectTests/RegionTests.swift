import AppKit
import GitKit
@testable import ProjectKit
import Testing
@testable import WorkbenchKit
@testable import WorkspaceApp
import WorkspaceCore

extension ProjectWindows {
    /// 所有文件、提交和终端输出均来自临时样本。
    private func comparisonProject(_ box: Fixture, longDiff: Bool = true) async throws -> ProjectSession {
        try await box.git("init", "-q")
        try box.write("README.md", "# 路线规划\n\n选择目的地，按距离排序。\n")
        try box.write("测试/main.swift", "// 测试入口\n")
        let source = """
        import Foundation

        struct Route {
            let name: String
            let distance: Double
            let duration: Int

            var title: String {
                let minutes = duration / 60
                return "\\(name) · \\(minutes) 分钟"
            }
        }

        func routes(nearby: [Route]) -> [Route] {
            nearby
                .filter { $0.distance < 20 }
                .sorted { $0.duration < $1.duration }
        }

        """
        let rows = longDiff ? (1...80).map { "let stop\($0) = \($0)" }.joined(separator: "\n") : ""
        try box.write("源码/main.swift", source + "\n" + rows + "\n")
        try await box.commit("添加路线规划")
        try box.write("源码/main.swift", source.replacing("< 20", with: "< 50").replacing("duration <", with: "distance <").replacing("$1.duration", with: "$1.distance")
                      + "\n" + rows.replacing(" = ", with: " = 10 + ") + "\n")
        try box.write("README.md", "# 路线规划\n\n展示 50 公里内的路线，按距离排序。\n")
        return try await box.session()
    }

    private func code(_ root: NSView?) -> CodeContainer? {
        guard let root, !root.isHidden else { return nil }
        if let code = root as? CodeContainer { return code }
        for child in root.subviews { if let found = code(child) { return found } }
        return nil
    }

    @Test func comparisonSizesAndKeyboardRoutes() async throws {
        try await withFixture { box in
            let session = try await comparisonProject(box)
            let (desk, projects) = make(box), commands = ProjectCommands(coordinator: projects)
            let palette = FilePalette(projects: projects)
            desk.showFileSearch = { _ = palette.make($0) }
            desk.onLayoutChange = { palette.checkOrigin() }
            let id = desk.open(.project(ProjectPane(path: session.path)))
            let panel = try #require(desk.content(id) as? ProjectPanel), model = panel.model
            let terminal = try #require(panel.terminal), before = try #require(pid(panel))
            let window = try #require(panel.view.window), container = panel.container
            window.layoutIfNeeded()
            terminal.session.send("echo 运行$((6*7)); sleep 300\n")
            try await wait { terminal.session.text.contains("运行42") && terminal.session.foregroundProgram == "sleep" }
            let header = try #require((container.superview as? PanelView)?.header)
            let menu = try #require(desk.menu(for: id).item(withTitle: "布局")?.submenu)
            let index = menu.indexOfItem(withTitle: "文件 + Git + 终端")
            try #require(index >= 0)
            menu.performActionForItem(at: index)
            window.layoutIfNeeded()
            let all: Set<ProjectView> = [.files, .git, .terminal]
            #expect(container.visible == all && window.firstResponder === terminal.view)
            #expect(LaunchTimeline.visibleTerminal(in: desk) === terminal)
            #expect(header.segments.accessibilityLabel()?.contains("同时显示") == true)
            #expect(header.closeButton.accessibilityLabel() == "关闭面板" && container.divider.button.accessibilityLabel() == "收起终端")
            let selected = try #require(desk.menu(for: id).item(withTitle: "布局")?.submenu?.items)
            #expect(selected.filter { $0.state == .on }.map(\.title) == ["文件 + Git + 终端"])
            #expect(selected.allSatisfy { $0.image != nil })
            let git = try #require(container.regions[.git]), files = try #require(container.regions[.files])
            let choicesMenu = try #require(desk.menu(for: id).item(withTitle: "切换区域")?.submenu)
            #expect(choicesMenu.items.map(\.title) == ["终端", "文件", "Git"])
            #expect(files.accessibilityRole() == .group && git.accessibilityRole() == .group)
            #expect(files.accessibilityLabel() == "文件" && terminal.view.accessibilityLabel()?.contains("当前输入区域") == true)
            let change = try #require(session.status?.changes.first { $0.path == "源码/main.swift" })
            session.commit.set(change, selected: true)
            session.commit.message = "调整路线排序"
            let choices = session.commit.selection
            model.show(.log)
            model.log.query.text = "路线"
            model.log.reload()
            await model.log.finishLoading()
            let commit = try #require(model.log.rows.first?.id)
            model.log.select(commit)
            await model.log.finishLoading()
            model.show(.changes)
            model.show(change)
            await model.changes.finishLoading()
            let previous = try #require(model.adjacentChange(-1))
            model.show(previous)
            #expect(model.adjacentChange(1)?.id == change.id && session.commit.selection == choices)
            model.show(change)
            await model.changes.finishLoading()
            model.showFile(session.path + "/README.md")
            await model.viewer?.finishLoading()
            #expect(projects.markdown != nil)
            commands.cycleMarkdown(nil)
            #expect(model.viewer?.mode == .source)
            commands.showTerminal(nil)
            #expect(projects.markdown == nil)
            commands.cycleMarkdown(nil)
            #expect(model.viewer?.mode == .source)
            try await wait { window.layoutIfNeeded(); return code(git) != nil }
            let diff = try #require(code(git))
            diff.scroll(toLine: 8)
            #expect(diff.topLine == 8)
            let tab = try #require(desk.layout.tab(containing: id))
            for i in 0..<30 {
                for j in 0..<4 { window.sendEvent(try shift(j % 2 == 0, Double(i + 1) + Double(j) * 0.05)) }
                let cancelled = try #require(palette.panel?.initialFirstResponder as? NSTextField)
                let last = model.previousRegion
                #expect(palette.control(cancelled, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
                #expect(window.firstResponder === terminal.view && model.view == .terminal && model.previousRegion == last)
                desk.findFile(nil)
                let field = try #require(palette.panel?.initialFirstResponder as? NSTextField)
                field.stringValue = "源码/main.swift:5"
                palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
                try await wait { palette.model?.selected?.line == 5 }
                #expect(palette.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
                try await wait { window.layoutIfNeeded(); return palette.panel == nil && code(files)?.topLine == 5 }
                #expect(window.firstResponder === files && model.view == .files && model.file == session.path + "/源码/main.swift")
                commands.previousRegion(nil)
                #expect(window.firstResponder === terminal.view && model.view == .terminal)
                panel.focusEntered(diff.textView, byClick: true)
                #expect(window.makeFirstResponder(diff.textView))
                #expect(model.view == .git && model.selectedChange == change.id && model.changes.change == change)
                #expect(diff.topLine == 8 && code(git) === diff && model.log.query.text == "路线" && model.log.selection == commit)
                commands.showTerminal(nil)
                #expect(window.firstResponder === terminal.view)
                #expect(panel.terminal === terminal)
                #expect(pid(panel) == before, "第 \(i + 1) 轮，\(terminal.session.state)")
                #expect(session.commit.selection == choices && session.commit.message == "调整路线排序")
                #expect(container.visible == all && desk.layout.panels.map(\.id) == [id] && desk.layout.tab(containing: id)?.id == tab.id)
            }
            model.show(.log)
            #expect(model.log.selection == commit && model.log.query.text == "路线")
            model.show(.changes)
            commands.showTerminal(nil)
            window.setContentSize(NSSize(width: 1440, height: 900))
            window.layoutIfNeeded()
            #expect(container.visible == all && abs(files.frame.width / (files.frame.width + git.frame.width) - 0.55) < 0.002)
            container.comparison.resize?((container.bounds.width - 6) * 0.59)
            model.resizeTerminal(0.4)
            window.layoutIfNeeded()
            let original = [git.frame, files.frame, terminal.view.frame]
            @MainActor func size(_ width: CGFloat, _ height: CGFloat) {
                let delta = NSSize(width: width - container.bounds.width, height: height - container.bounds.height)
                window.setContentSize(NSSize(width: window.contentView!.bounds.width + delta.width,
                                             height: window.contentView!.bounds.height + delta.height))
                window.layoutIfNeeded()
            }
            size(980, 600)
            #expect(container.visible == all)
            size(979, 600)
            #expect(container.visible == [.git, .terminal])
            size(988, 600)
            #expect(container.visible == [.git, .terminal])
            size(1004, 600)
            #expect(container.visible == all)
            size(420, 600)
            #expect(container.bounds.width == 420 && container.visible == [.git, .terminal])
            commands.showFiles(nil)
            #expect(container.visible == [.files, .terminal] && window.firstResponder === files)
            size(420, 479)
            #expect(container.visible == [.files])
            commands.showTerminal(nil)
            #expect(container.visible == [.terminal] && window.firstResponder === terminal.view)
            size(420, 486)
            #expect(container.visible == [.terminal])
            size(420, 504)
            #expect(container.visible == [.files, .terminal])
            window.setContentSize(NSSize(width: 1440, height: 900))
            window.layoutIfNeeded()
            let saved = model.pane(directory: session.path)
            let restored = box.window(session, saved)
            #expect(restored.arrangement == .comparisonTerminal && restored.fileFraction == model.fileFraction)
            #expect(restored.terminalFraction == 0.4 && restored.content == .files && restored.view == .terminal)
            restored.close()
            #expect(container.visible == all && [git.frame, files.frame, terminal.view.frame] == original)
            panel.model.collapseTerminal()
            #expect(container.visible == [.files, .git] && model.arrangement == .comparison && model.view == .files)
            commands.showTerminal(nil)
            #expect(container.visible == all && window.firstResponder === terminal.view)
            #expect(LaunchTimeline.visibleTerminal(in: desk) === terminal)
            size(420, 420)
            model.arrange(.single)
            size(1100, 700)
            #expect(container.visible == [.terminal] && panel.terminal === terminal)
            await desk.shutdown()
        }
    }

    @Test func comparisonRespectsTrustAndOuterLayout() async throws {
        try await withFixture { box in
            let (desk, projects) = make(box)
            let id = desk.open(.project(ProjectPane(path: box.project.path, view: .files)))
            let panel = try #require(desk.content(id) as? ProjectPanel)
            let session = panel.model.session
            try await wait { session.isLoaded }
            #expect(panel.model.availableLayouts == [.single, .contentTerminal])
            panel.model.arrange(.comparison)
            #expect(panel.model.arrangement == .single)
            try await box.git("init", "-q")
            try box.write("a.txt", "a")
            try await box.commit("空白项目")
            try await wait { session.repository != nil }
            let window = try #require(panel.view.window)
            window.layoutIfNeeded()
            panel.model.arrange(.comparison)
            panel.model.show(.log)
            #expect(session.status == nil && !session.isTrusted && panel.container.visible == [.files, .git])
            #expect(panel.terminal == nil && window.firstResponder === panel.focusView)
            let otherID = desk.open(.project(ProjectPane(path: session.path, view: .git, isPinned: true)))
            let other = try #require(desk.content(otherID) as? ProjectPanel)
            window.layoutIfNeeded()
            #expect(panel.container.visible == [.git] && other.model.arrangement == .single)
            #expect(projects.fileDestination(otherID) == .existing(id, panel.title))
            desk.reveal(id)
            desk.toggleZoom(nil)
            window.layoutIfNeeded()
            #expect(panel.container.visible == [.files, .git] && other.view.isHiddenOrHasHiddenAncestor)
            desk.toggleZoom(nil)
            window.layoutIfNeeded()
            let frame = try #require(panel.view.superview?.frame)
            let tile = try #require(panel.view.superview?.superview as? TileView)
            let gutter = CGPoint(x: frame.maxX + 3, y: frame.midY)
            tile.beginResize(at: gutter, clicks: 1)
            tile.continueResize(to: CGPoint(x: gutter.x + 65, y: gutter.y))
            window.layoutIfNeeded()
            #expect(panel.view.superview?.frame.width != frame.width)
            tile.beginResize(at: CGPoint(x: panel.view.superview!.frame.maxX + 3, y: frame.midY), clicks: 2)
            window.layoutIfNeeded()
            #expect(abs((panel.view.superview?.frame.width ?? 0) - frame.width) < 1)
            let tab = try #require(desk.layout.tab(containing: id)?.id)
            desk.dragChanged(isActive: true, succeeded: false)
            desk.newTab(nil)
            desk.dragChanged(isActive: false, succeeded: false)
            #expect(desk.layout.windows.first?.activeTab == tab && desk.focusedPanel == id && desk.layout.panels.count == 2)
            #expect(other.model.isPinned && other.model.view == .git && other.terminal == nil)
            // 原地快速重建，不能丢掉下一次仓库事件或让 Git 抢回焦点。
            for _ in 0..<5 {
                try FileManager.default.removeItem(at: box.project.appendingPathComponent(".git"))
                session.refresh()
                try await wait { panel.model.gitUnavailable && panel.container.visible == [.files] }
                #expect(panel.status?.level == .attention && panel.model.view == .files && window.firstResponder === panel.focusView)
                let focused = window.firstResponder
                try await box.git("init", "-q")
                try await wait { session.repository != nil && !panel.model.gitUnavailable }
                #expect(window.firstResponder === focused && panel.model.view == .files && session.status == nil)
            }
            await desk.shutdown()
        }
    }

    @Test func comparisonOffscreen() async throws {
        try await withFixture { box in
            let session = try await comparisonProject(box, longDiff: false)
            let (desk, _) = make(box)
            let id = desk.open(.project(ProjectPane(path: session.path)))
            let panel = try #require(desk.content(id) as? ProjectPanel)
            let window = try #require(panel.view.window), surface = try #require(panel.view.superview)
            let terminal = try #require(panel.terminal)
            window.layoutIfNeeded()
            panel.model.arrange(.comparisonTerminal)
            let change = try #require(session.status?.changes.first { $0.path == "源码/main.swift" })
            panel.model.show(change)
            session.commit.set(change, selected: true)
            session.commit.message = "扩大路线范围并按距离排序"
            await panel.model.changes.finishLoading()
            let path = session.path + "/源码/main.swift"
            await session.tree.reveal(path)
            panel.model.showFile(path)
            await panel.model.viewer?.finishLoading()
            window.layoutIfNeeded()
            // 备用屏幕只放脱敏样例，不截取本机 shell 提示符。
            let script = #"""
            printf '\033[?1049h'
            draw() {
                printf '\033[2J\033[H\033[36m示例项目\033[0m  $ swift test --filter RouteTests\n\n'
                printf 'Test Suite RouteTests started\n'
                printf '  \033[32m✓\033[0m filtersNearbyRoutes\n'
                printf '  \033[32m✓\033[0m sortsByDistance\n'
                printf '  \033[32m✓\033[0m formatsTravelTime\n\n'
                printf '3 tests passed\n'
            }
            trap draw WINCH
            draw
            while :; do sleep 0.1; done
            """#
            try script.write(to: box.root.appendingPathComponent("sample.sh"), atomically: true, encoding: .utf8)
            terminal.session.send("exec /bin/sh ../sample.sh\n")
            try await wait { terminal.session.text.contains("3 tests passed") }
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: appearance)
                for width in [1100, 1440, 434] {
                    let narrow = width == 434
                    window.setContentSize(NSSize(width: width, height: width == 1440 ? 900 : 700))
                    panel.model.select(narrow ? .git : .files)
                    for _ in 0..<6 {
                        window.layoutIfNeeded()
                        try await Task.sleep(for: .milliseconds(40))
                    }
                    #expect(panel.container.visible.count == (narrow ? 2 : 3))
                    if narrow { #expect(panel.container.bounds.width == 420) }
                    let image = try #require(surface.bitmapImageRepForCachingDisplay(in: surface.bounds))
                    surface.cacheDisplay(in: surface.bounds, to: image)
                    if let directory = ProcessInfo.processInfo.environment["WORKSPACE_REGION_RENDER_DIR"] {
                        let name = "phase3-\(narrow ? 420 : width)-\(appearance == .aqua ? "light" : "dark").png"
                        let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
                        let data = try #require(image.representation(using: .png, properties: [:]))
                        try data.write(to: url)
                    }
                }
            }
            await desk.shutdown()
        }
    }
}
