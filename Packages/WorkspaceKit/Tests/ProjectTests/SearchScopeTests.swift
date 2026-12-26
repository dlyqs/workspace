import AppKit
@testable import ProjectKit
import Testing
@testable import WorkbenchKit
@testable import WorkspaceApp
import WorkspaceCore

extension OpenList {
    private func saveSearch(_ window: NSWindow, _ name: String) async throws {
        guard let path = ProcessInfo.processInfo.environment["WORKSPACE_TEXT_RENDER_DIR"] else { return }
        let frame = try #require(window.contentView?.superview)
        for _ in 0..<4 {
            window.layoutIfNeeded()
            frame.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        let image = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: image)
        let data = try #require(image.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name).png"))
    }

    @Test func projectScopesKeepQueryAndOrigin() async throws {
        try await withFixture { box in
            let app = App(box), desk = app.workbench!, palette = SearchPalette(launcher: app.launcher)
            let files = palette.files
            desk.onLayoutChange = { files.checkOrigin(); app.launcher.layoutChanged() }
            try box.write("Sources/路径.swift", "import Foundation\r\nlet 路径 = \"/main\"\r\nprint(路径)")
            try box.write("Tests/路径.swift", "// 测试路径\nlet id = 1")
            try box.write("说明.md", "# 说明\n")
            let id = desk.open(.project(ProjectPane(path: box.project.path, view: .files)))
            let model = try #require(app.projects.current)
            model.showFile(box.project.path + "/说明.md")
            await model.viewer?.finishLoading()
            let window = try #require(desk.focusedWindow.flatMap(desk.window))
            window.layoutIfNeeded()
            let original = window.firstResponder, recent = model.session.recentFiles, history = model.history.current
            let popup = palette.make()
            let field = try #require(popup.initialFirstResponder as? NSTextField)
            field.stringValue = "路径"
            palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            let control = try #require(popup.contentView?.subviews.compactMap { $0 as? NSSegmentedControl }.first)
            #expect(control.selectedSegment == 0)
            control.selectedSegment = 1
            try #require(control.sendAction(control.action, to: control.target))
            let filePanel = try #require(files.panel), search = try #require(files.model)
            try await wait { search.results.count == 2 && search.preview != nil }
            #expect(search.query == "路径" && palette.panel == nil)
            search.move(1)
            try await wait { search.preview != nil }
            guard case let .lines(_, line, _) = search.preview else { Issue.record("缺少文件预览"); return }
            #expect(line == "// 测试路径")
            try await saveSearch(filePanel, "files")
            let shortcut = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift, .command],
                timestamp: 0, windowNumber: 0, context: nil, characters: "F", charactersIgnoringModifiers: "F", isARepeat: false, keyCode: 3))
            #expect(filePanel.performKeyEquivalent(with: shortcut))
            let text = try #require(files.textSearch)
            try await wait { text.results.count == 3 }
            #expect(text.query.term == "路径" && files.model == nil && search.preview == nil)
            text.query.directory = "Sources"
            text.query.includeIgnored = true
            files.switchScope(.files)
            #expect(files.model?.includeIgnored == true && text.query.term.isEmpty)
            files.switchScope(.text)
            let filtered = try #require(files.textSearch)
            try await wait { filtered.results.count == 2 }
            #expect(filtered.query.directory == "Sources")
            try await saveSearch(try #require(files.panel), "filters")
            files.switchScope(.opened)
            #expect(palette.model?.query == "路径" && files.panel == nil && filtered.results.isEmpty)
            #expect(palette.model?.handle(#selector(NSResponder.cancelOperation(_:))) == true)
            #expect(palette.panel == nil && desk.focusedPanel == id && window.firstResponder === original)
            #expect(model.history.current == history && model.session.recentFiles == recent && model.file?.hasSuffix("说明.md") == true)
            await desk.shutdown()
        }
    }

    @Test func commandReturnFromTextOpensNewTab() async throws {
        try await withFixture { box in
            let app = App(box), desk = app.workbench!, palette = SearchPalette(launcher: app.launcher)
            let files = palette.files
            desk.onLayoutChange = { files.checkOrigin() }
            try box.write("入口.md", "标题\n\n查找内容\n结束")
            let id = desk.open(.project(ProjectPane(path: box.project.path, view: .files)))
            let before = app.tabs, original = try #require(app.projects.current)
            let popup = try #require(files.make(id, text: true))
            let text = try #require(files.textSearch)
            text.query.term = "查找内容"
            try await wait { text.selected != nil }
            let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            #expect(popup.performKeyEquivalent(with: enter))
            try await wait { app.tabs == before + 1 }
            #expect(original.file == nil && original.history.current == nil && desk.focusedPanel != id)
            #expect(app.projects.current?.viewer?.currentLine == 3 && app.projects.current?.textSearch === text)
            desk.reveal(id)
            #expect(text.query.term.isEmpty && text.results.isEmpty)
            await desk.shutdown()
        }
    }

    @Test func noProjectDoesNotStartScanner() async throws {
        try await withFixture { box in
            let app = App(box), desk = app.workbench!, palette = SearchPalette(launcher: app.launcher)
            desk.newTab(nil)
            _ = palette.make()
            palette.switchScope(.text)
            #expect(palette.model?.problem?.contains("选择文件夹") == true)
            #expect(palette.files.panel == nil && palette.files.textSearch == nil && app.projects.current == nil)
            palette.close()
            await desk.shutdown()
        }
    }
}

extension ProjectWindows {
    @Test func previewValidatesPathsAndLineNumbers() async throws {
        try await withFixture { box in
            try box.write("中文.txt", "前一行\r\n目标😀\r\n下一行")
            let root = box.project.path
            let file = FileMatch(path: "中文.txt", line: 2)
            guard case let .lines(previous, current, next) = FilePreview.read(file, root: root) else {
                Issue.record("未读取合法文件"); return
            }
            #expect(previous == "前一行" && current == "目标😀" && next == "下一行")
            try FileManager.default.createSymbolicLink(atPath: root + "/link", withDestinationPath: root + "/中文.txt")
            for match in [FileMatch(path: "link", line: nil), FileMatch(path: "../中文.txt", line: nil),
                          FileMatch(path: "中文.txt", line: 0), FileMatch(path: "中文.txt", line: 1000)] {
                guard case .message = FilePreview.read(match, root: root) else { Issue.record("应拒绝失效目标"); continue }
            }
            try FileManager.default.removeItem(atPath: root + "/中文.txt")
            guard case .message = FilePreview.read(file, root: root) else { Issue.record("旧文件已被移除"); return }
        }
    }
}

extension ProjectWindows {
    @Test func initialListDoesNotReplaceTypedQuery() async throws {
        try await withFixture { box in
            try box.write("alpha.txt", "a")
            try box.write("beta.txt", "b")
            let (desk, projects) = make(box)
            let id = desk.open(.project(ProjectPane(path: box.project.path, view: .files)))
            let palette = FilePalette(projects: projects)
            _ = try #require(palette.make(id))
            try await wait { palette.model?.results.count == 2 }
            palette.close()
            _ = try #require(palette.make(id))
            let current = try #require(palette.model)
            current.query = "beta"
            try await wait { !current.searching }
            #expect(current.results.map(\.path) == ["beta.txt"])
            palette.close()
            let popup = try #require(palette.make(id))
            try #require(popup.makeFirstResponder(popup.initialFirstResponder))
            try await wait { palette.model?.results.count == 2 }
            #expect(palette.model?.selected?.path == "alpha.txt" && palette.model?.preview == nil)
            palette.close()
            await desk.shutdown()
        }
    }
}
