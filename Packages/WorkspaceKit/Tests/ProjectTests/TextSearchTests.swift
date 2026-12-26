import AppKit
@testable import ProjectKit
import Testing
@testable import WorkspaceApp
@testable import WorkbenchKit
import WorkspaceCore

@MainActor @Suite(.serialized) struct TextSearchTests {
    @Test func literalScopeAndLineNumbers() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("源码/甲.swift", "首行\r\n中文 [a.b] [A.B] [axb]\r\n尾行")
            try box.write("源码/次/乙.SWIFT", "空")
            try "前\r\n后\r\n中文 [a.b]".write(to: box.project.appendingPathComponent("源码/次/乙.SWIFT"), atomically: true, encoding: .utf16)
            try box.write("源码/丙.md", "[A.b]")
            try box.write("源码2/丁.swift", "[a.b]")
            try box.write("node_modules/a.swift", "[a.b]")
            try box.write(".gitignore", "ignore.txt\n")
            try box.write("ignore.txt", "[a.b]")
            try box.write("binary", "\0[a.b]")
            try box.write("denied", "[a.b]")
            try box.write("word", "prefixTool tool_tools TOOL\n工具tool\n(tool)\ntool42 tool")
            let denied = box.project.appendingPathComponent("denied").path
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: denied)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: denied) }
            try FileManager.default.createSymbolicLink(atPath: box.project.path + "/link", withDestinationPath: "源码/甲.swift")
            let session = try await box.session()
            let search = TextSearch(session: session)
            defer { search.close() }
            let files = FileSearch(session: session)
            defer { files.close() }
            try await wait { !session.fileIndex.scanning }
            #expect(search.filesRead == 0 && !search.searching)
            search.query.term = "[a.b]"
            try await wait { !search.searching }
            let paths = search.results.map { "\($0.path):\($0.line)" }.sorted()
            var expected = ["源码/甲.swift:2", "源码/甲.swift:2", "源码/次/乙.SWIFT:3", "源码/丙.md:1", "源码2/丁.swift:1"]
            if geteuid() == 0 { expected.append("denied:1") }
            #expect(paths == expected.sorted())
            #expect(search.status.contains(geteuid() == 0 ? "跳过 1" : "跳过 2"))
            let first = try #require(search.results.first { $0.path == "源码/甲.swift" })
            #expect(first.previous == "首行" && first.next == "尾行" && first.before == "中文 ")
            search.query.directory = "源码/"
            search.query.extensions = ".swift, txt"
            search.query.caseSensitive = true
            try await wait { !search.searching }
            #expect(search.results.map(\.path).sorted() == ["源码/甲.swift", "源码/次/乙.SWIFT"].sorted())
            search.query.directory = "../"
            #expect(!search.searching && search.results.isEmpty && search.filesRead == 0)
            search.query = TextQuery()
            search.query.term = "[a.b]"
            search.query.includeIgnored = true
            try await wait { !search.searching }
            #expect(search.results.count == expected.count + 2)
            #expect(!files.results.contains { $0.path == "ignore.txt" })
            search.query = TextQuery()
            search.query.term = "tool"
            search.query.wholeWord = true
            try await wait { !search.searching }
            #expect(search.results.map(\.line) == [1, 3, 4])
            #expect(search.results.map(\.match) == ["TOOL", "tool", "tool"])
        }
    }

    @Test func longLinesTruncationAndChangedFiles() async throws {
        try await withFixture { box in
            let long = String(repeating: "字", count: 6500) + "目标"
            try box.write("a.txt", "前言\r\n" + long + "\r\n尾行")
            try box.write("b.txt", "目标\n目标" + String(repeating: "b", count: 10 << 20) + "\n目标")
            let session = try await box.session(trusted: false)
            let search = TextSearch(session: session)
            defer { search.close() }
            search.query.term = "目标"
            try await wait { !search.searching }
            #expect(search.results.map(\.line) == [2, 1])
            #expect(search.status.contains("截断"))
            let hit = try #require(search.selected)
            #expect(hit.before.count < 100 && hit.before.hasPrefix("…"))
            let opening = try hit.prepare(root: session.path, query: search.query)
            guard case let .text(content, _) = opening.state else { Issue.record("缺少命中正文"); return }
            let range = try #require(content.focusedRange)
            #expect((content.text as NSString).substring(with: range) == "目标" && content.lineCount == 3)
            try box.write("a.txt", "新增\r\n目标\r\n" + long + "\r\n尾行")
            let moved = try hit.prepare(root: session.path, query: search.query)
            #expect(moved.line == 3 && !opening.isCurrent(in: session.path))
            try box.write("a.txt", "甲目标\n乙目标")
            #expect(throws: FileOpening.Failure.self) { try hit.prepare(root: session.path, query: search.query) }
            try box.write("a.txt", "无")
            #expect(throws: FileOpening.Failure.self) { try hit.prepare(root: session.path, query: search.query) }
            try FileManager.default.removeItem(atPath: opening.path)
            try FileManager.default.createSymbolicLink(atPath: opening.path, withDestinationPath: "b.txt")
            #expect(throws: FileOpening.Failure.self) { try hit.prepare(root: session.path, query: search.query) }
        }
    }

    @Test func pagingCancellationAndClose() async throws {
        try await withFixture { box in
            try box.write("a.txt", String(repeating: "hit hit\n", count: 301))
            try box.write("b.md", "hit\n末项")
            let session = try await box.session(trusted: false)
            let search = TextSearch(session: session)
            search.query.term = "hit"
            try await wait { !search.searching }
            let first = search.results
            #expect(first.count == 300 && search.hasMore && first.last?.line == 150)
            search.changePage(1)
            try await wait { !search.searching }
            let second = search.results
            #expect(second.count == 300 && search.hasMore && second.first?.line == 151)
            search.changePage(1)
            try await wait { !search.searching }
            #expect(search.results.count == 3 && !search.hasMore && search.pageNumber == 3)
            #expect(Set((first + second + search.results).map(\.id)).count == 603)
            search.changePage(-1)
            try await wait { !search.searching }
            #expect(search.results.map(\.id) == second.map(\.id))
            for _ in 0..<30 { search.query.term = "hit"; search.query.term = "末项" }
            try await wait { !search.searching }
            #expect(search.pageNumber == 1 && search.results.map(\.path) == ["b.md"])
            search.query.term = "hit"
            search.close()
            try await Task.sleep(for: .milliseconds(150))
            #expect(search.results.isEmpty && search.query.term.isEmpty && search.filesRead == 0 && !search.searching)
        }
    }
}

extension ProjectWindows {
    private func renderSearch(_ window: NSWindow, _ name: String) async throws {
        guard let path = ProcessInfo.processInfo.environment["WORKSPACE_TEXT_RENDER_DIR"] else { return }
        let view = try #require(window.contentView?.superview)
        for _ in 0..<4 {
            window.layoutIfNeeded()
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("phase6-\(name).png"))
    }

    @Test func textSearchFromTerminalAndBack() async throws {
        try await withFixture { box in
            try box.write("a.swift", (1...120).map { $0 == 5 || $0 == 60 ? "😀 \($0) 测试词" : "第 \($0) 行" }.joined(separator: "\r\n"))
            try box.write("b.md", "# 标题\n\n测试词")
            let (desk, projects) = make(box)
            let palette = FilePalette(projects: projects)
            desk.showFileSearch = { _ = palette.make($0) }
            desk.showTextSearch = { _ = palette.make($0, text: true) }
            desk.onLayoutChange = { palette.checkOrigin() }
            projects.open(box.project.path)
            projects.current?.select(.terminal)
            let id = try #require(desk.focusedPanel), panel = try #require(desk.content(id) as? ProjectPanel)
            let window = try #require(panel.view.window), terminal = try #require(panel.terminal), before = try #require(pid(panel))
            window.layoutIfNeeded()
            #expect(window.makeFirstResponder(terminal.focusView))
            let commands = ProjectCommands(coordinator: projects)
            let menu = MainMenu.make(workbench: desk, projects: commands)
            let edit = try #require(menu.items.compactMap(\.submenu).first { $0.title == "编辑" })
            let local = try #require(edit.item(withTitle: "查找"))
            #expect(local.target == nil && local.action == #selector(NSTextView.performFindPanelAction(_:)))
            let item = try #require(edit.item(withTitle: "在项目中查找正文"))
            #expect(desk.validateMenuItem(item))
            #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
            let search = try #require(palette.textSearch), popup = try #require(palette.panel)
            popup.layoutIfNeeded()
            let field = try #require(popup.initialFirstResponder as? NSTextField)
            #expect(popup.makeFirstResponder(field))
            #expect(search.filesRead == 0 && !search.searching && palette.model == nil)
            field.stringValue = "测试词"
            palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            try await wait { !search.searching }
            popup.layoutIfNeeded()
            #expect(search.results.map(\.line) == [5, 60, 3])
            let editor = NSTextView()
            editor.setMarkedText("输入", selectedRange: NSRange(location: 0, length: 2), replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(!palette.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
            #expect(!palette.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
            editor.unmarkText()
            #expect(palette.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
            #expect(search.selected?.line == 60 && panel.model.file == nil && search.session.recentFiles.isEmpty)
            #expect(panel.model.history.current == nil && panel.model.view == .terminal)
            try await renderSearch(popup, "results")
            #expect(palette.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
            try await wait { panel.model.viewer?.jump?.line == 60 }
            @MainActor func code(in view: NSView) -> CodeContainer? {
                if let result = view as? CodeContainer { return result }
                for child in view.subviews { if let found = code(in: child) { return found } }
                return nil
            }
            try await wait { window.layoutIfNeeded(); return code(in: panel.view)?.textView.highlightedLine == 60 }
            let shown = try #require(code(in: panel.view))
            let range = shown.textView.selectedRange()
            #expect((shown.textView.string as NSString).substring(with: range) == "测试词")
            #expect(palette.panel == nil && panel.model.textSearch === search && search.position == 1)
            try await renderSearch(window, "hit")
            #expect(search.session.recentFiles.first?.line == 60 && panel.model.history.current?.line == 60)
            search.move(1)
            search.openSelected?()
            try await wait { panel.model.file?.hasSuffix("/b.md") == true }
            #expect(panel.model.viewer?.mode == .source && panel.model.viewer?.currentLine == 3)
            search.move(-1)
            search.openSelected?()
            try await wait { panel.model.file?.hasSuffix("/a.swift") == true }
            #expect(panel.model.viewer?.currentLine == 60 && panel.model.history.back.last?.line == 3)
            commands.goBack(nil)
            try await wait { panel.model.file?.hasSuffix("/b.md") == true }
            #expect(search.position == 1 && panel.model.viewer?.currentLine == 3)
            search.showResults?()
            #expect(palette.panel != nil && palette.textSearch === search && search.results.count == 3)
            palette.close()
            #expect(search.query.term.isEmpty && search.results.isEmpty && panel.model.textSearch == nil)
            commands.previousRegion(nil)
            #expect(panel.model.view == .terminal && pid(panel) == before)
            terminal.session.send("echo TEXT$((111+222))\n")
            try await wait { terminal.session.text.contains("TEXT333") }
            await desk.shutdown()
        }
    }

    @Test func textSearchRequiresExplicitSwitchAndFollowsFileDestination() async throws {
        try await withFixture { box in
            try box.write("文件.txt", "逐项查找")
            let (desk, projects) = make(box)
            let palette = FilePalette(projects: projects)
            desk.onLayoutChange = { palette.checkOrigin() }
            let root = box.project.path
            let first = desk.open(.project(ProjectPane(path: root, view: .files)))
            let pinned = desk.open(.project(ProjectPane(path: root, view: .terminal, isPinned: true)))
            let window = try #require(desk.focusedWindow.flatMap(desk.window))
            window.layoutIfNeeded()
            _ = try #require(palette.make(pinned))
            let files = try #require(palette.model)
            files.query = "逐项查找"
            try await wait { !files.session.fileIndex.scanning && !files.searching }
            #expect(files.results.isEmpty && palette.textSearch == nil)
            palette.switchToText()
            let search = try #require(palette.textSearch)
            try await wait { search.results.count == 1 }
            #expect(palette.model == nil && search.query.term == "逐项查找")
            palette.confirmText()
            search.query.term = "另一个词"
            try await wait { !search.searching }
            #expect(desk.focusedPanel == pinned && projects.current?.file == nil)
            search.query.term = "逐项查找"
            try await wait { !search.searching }
            palette.confirmText()
            try await wait { desk.focusedPanel == first }
            #expect(projects.current?.textSearch === search && projects.current?.viewer?.currentLine == 1)
            #expect(desk.layout.panels.count == 2)
            let other = box.root.appendingPathComponent("另一个项目")
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            desk.open(.project(ProjectPane(path: other.path, view: .files)), inNewTab: true)
            #expect(search.results.isEmpty && search.query.term.isEmpty && palette.textSearch == nil)
            desk.reveal(first)
            #expect(projects.current?.textSearch == nil)
            await desk.shutdown()
        }
    }
}

extension ProjectWindows {
    /// 固定 100 MiB 的真实文件样本，每个文件第 257 行有一处命中。计时包括输入防抖。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKSPACE_TEXT_BENCH"] == "1"))
    func textSearchBenchmark() async throws {
        try await withFixture { box in
            let root = box.project
            try await Task.detached {
                let row = String(repeating: "abcdefghijklmnop", count: 7) + "012345678901234\n"
                var data = Data(String(repeating: row, count: 8192).utf8)
                data.replaceSubrange(32768..<32777, with: "hit-value".utf8)
                try #require(data.count == 1 << 20)
                for i in 0..<100 { try data.write(to: root.appendingPathComponent(String(format: "%02d.txt", i))) }
            }.value
            let session = try await box.session(trusted: false)
            let search = TextSearch(session: session)
            let now = { ProcessInfo.processInfo.systemUptime * 1000 }
            let baseline = Self.memory()
            var peak = baseline, first: [Double] = [], full: [Double] = [], absent: [Double] = [], cancelled: [Double] = []
            for iteration in 0...30 {
                let start = now()
                search.query.term = "HIT-VALUE"
                while search.results.isEmpty && search.searching && now() - start < 10000 {
                    peak = max(peak, Self.memory())
                    try await Task.sleep(for: .milliseconds(1))
                }
                let arrival = now() - start
                try #require(search.selected?.path == "00.txt" && search.selected?.line == 257)
                while search.searching && now() - start < 10000 {
                    peak = max(peak, Self.memory())
                    try await Task.sleep(for: .milliseconds(2))
                }
                let elapsed = now() - start
                try #require(search.results.count == 100 && search.results.allSatisfy { $0.line == 257 })
                let miss = now()
                search.query.term = "absent-value"
                try await wait(.seconds(10)) { !search.searching }
                try #require(search.results.isEmpty && search.filesRead == 100)
                if iteration > 0 {
                    first.append(arrival)
                    full.append(elapsed)
                    absent.append(now() - miss)
                } else {
                    print(String(format: "首次已知命中 %.2f / 完成 %.2f / 无命中 %.2f ms", arrival, elapsed, now() - miss))
                }
                search.query.term = "HIT-VALUE"
                while search.results.isEmpty && search.searching { try await Task.sleep(for: .milliseconds(1)) }
                try #require(search.searching)
                let running = try #require(search.task)
                let cancel = now()
                search.query.term = ""
                await running.value
                cancelled.append(now() - cancel)
                #expect(search.results.isEmpty && !search.searching && search.filesRead == 0)
            }
            func report(_ name: String, _ values: [Double]) {
                let sorted = values.sorted()
                print(String(format: "%@ n=%d P50 %.2f / P95 %.2f / max %.2f ms", name, sorted.count,
                             sorted[sorted.count / 2], sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1], sorted.last!))
            }
            report("已知命中首批", first)
            report("已知命中完成", full)
            report("无命中完成", absent)
            report("取消至扫描任务退出", cancelled)
            search.close()
            try await Task.sleep(for: .milliseconds(200))
            print(String(format: "进程占用（MiB）基线 %.1f / 采样峰值 %.1f / 关闭后 %.1f", baseline, peak, Self.memory()))
            #expect(first.sorted()[28] <= 300)
            #expect(cancelled.allSatisfy { $0 <= 100 })
        }
    }
}
