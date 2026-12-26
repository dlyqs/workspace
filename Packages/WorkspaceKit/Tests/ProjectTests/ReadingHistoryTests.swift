import AppKit
import GitKit
@testable import ProjectKit
import Testing
@testable import WorkbenchKit
@testable import WorkspaceApp
import WorkspaceCore

extension ProjectWindows {
    private func codeInRegion(_ root: NSView?) -> CodeContainer? {
        guard let root, !root.isHidden else { return nil }
        if let code = root as? CodeContainer { return code }
        for child in root.subviews { if let code = codeInRegion(child) { return code } }
        return nil
    }

    @Test func navigateFromFileThroughMarkdownAndDiff() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            let rows = (1...180).map { "原文 \($0)\n" }.joined()
            try box.write("甲/同名.txt", rows)
            try box.write("乙/同名.txt", rows)
            try box.write("说明.md", "# 说明\n\n## 示例\n\n" + rows)
            try await box.commit("首次提交")
            try box.write("说明.md", "# 说明\n\n## 示例\n\n" + rows.replacing("原文", with: "新版"))
            let session = try await box.session()
            let (desk, projects) = make(box), commands = ProjectCommands(coordinator: projects)
            let id = desk.open(.project(ProjectPane(path: session.path, view: .files)))
            let panel = try #require(desk.content(id) as? ProjectPanel), model = panel.model
            let window = try #require(panel.view.window)
            let a = session.path + "/甲/同名.txt", b = session.path + "/乙/同名.txt"
            model.showFile(a)
            let viewer = try #require(model.viewer)
            await viewer.finishLoading()
            viewer.scrolled(80)
            model.showFile(b)
            await viewer.finishLoading()
            viewer.scrolled(25)
            viewer.follow("../说明.md#示例")
            await viewer.finishLoading()
            #expect(viewer.currentLine == 3 && viewer.mode == .reading)
            #expect(model.history.back.count == 2)
            let change = try #require(model.fileChanges.first)
            session.commit.set(change, selected: true)
            session.commit.message = "保留草稿"
            let selection = session.commit.selection
            model.review(change)
            await model.changes.finishLoading()
            #expect(model.view == .git && model.section == .changes)
            try await wait { window.layoutIfNeeded(); return codeInRegion(panel.container.regions[.git]) != nil }
            let diff = try #require(codeInRegion(panel.container.regions[.git]))
            let lines = try #require(diff.textView.lines)
            let index = try #require(lines.firstIndex { $0.new == 80 })
            #expect(lines[index].kind == .added)
            let top = Double(index - 5)
            diff.scroll(toLine: top)
            diff.onScroll?(diff.topLine)
            #expect(model.history.current?.line == Int(top))
            let point = diff.textView.convert(NSPoint(x: 15, y: CGFloat(index) * CodeContainer.lineHeight + 4), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let menu = try #require(diff.textView.menu(for: event))
            let action = menu.indexOfItem(withTitle: "在文件中查看第 80 行")
            try #require(action >= 0)
            menu.performActionForItem(at: action)
            await model.history.task?.value
            #expect(model.view == .files && viewer.currentLine == 80 && viewer.mode == .source)
            #expect(viewer.jump?.highlight == true)
            let recent = session.recentFiles
            commands.goBack(nil)
            await model.history.task?.value
            await model.changes.finishLoading()
            #expect(model.view == .git && model.selectedChange == change.id)
            try await wait { window.layoutIfNeeded(); return codeInRegion(panel.container.regions[.git])?.topLine == top }
            commands.goBack(nil)
            await model.history.task?.value
            await viewer.finishLoading()
            #expect(model.view == .files && viewer.mode == .reading && viewer.currentLine == 3)
            #expect(viewer.markdown?.headings.last?.title == "示例")
            commands.goBack(nil)
            await model.history.task?.value
            #expect(viewer.path == b && viewer.currentLine == 25)
            commands.goBack(nil)
            await model.history.task?.value
            #expect(viewer.path == a && !model.canGoBack && model.canGoForward)
            try await wait { window.layoutIfNeeded(); return codeInRegion(panel.container.regions[.files])?.topLine == 80 }
            commands.goForward(nil)
            await model.history.task?.value
            #expect(viewer.path == b && viewer.currentLine == 25 && session.recentFiles == recent)
            #expect(session.commit.message == "保留草稿" && session.commit.selection == selection)
            #expect(session.activity == nil && box.prompts.isEmpty)
            let status = try await session.repository?.status()
            #expect(status == session.status && status?.changes == [change])
            model.showFile(a)
            await viewer.finishLoading()
            #expect(!model.canGoForward)
            await desk.shutdown()
        }
    }

    @Test func treePreviewDoesNotCommitOrChangeOtherPanels() async throws {
        try await withFixture { box in
            for name in ["A", "B", "C"] { try box.write(name, String(repeating: name + "\n", count: 120)) }
            let session = try await box.session(trusted: false)
            let panel = box.window(session), other = box.window(session)
            defer { panel.close(); other.close() }
            let a = session.path + "/A", b = session.path + "/B", c = session.path + "/C"
            try await wait { session.tree.rows.count == 3 }
            other.showFile(b)
            await other.viewer?.finishLoading()
            panel.showFile(a)
            let original = try #require(panel.viewer)
            await original.finishLoading()
            original.scrolled(80)
            let recent = session.recentFiles
            panel.previewFile(b)
            await panel.preview?.finishLoading()
            panel.preview?.scrolled(23)
            panel.previewFile(c)
            await panel.preview?.finishLoading()
            #expect(panel.preview?.path == c && panel.treeSelection == c && panel.file == a)
            #expect(panel.pane(directory: nil).file == a && !panel.canGoBack && session.recentFiles == recent)
            panel.cancelPreview()
            #expect(panel.preview == nil && panel.viewer === original && panel.treeSelection == a)
            #expect(original.jump?.line == 80 && original.currentLine == 80)
            panel.previewFile(c)
            panel.confirmTreeSelection()
            await panel.viewer?.finishLoading()
            #expect(panel.preview == nil && panel.file == c && panel.history.back.count == 1 && session.recentFiles.first?.path == "C")
            panel.goBack()
            await panel.history.task?.value
            #expect(panel.file == a && panel.viewer?.currentLine == 80 && !other.canGoBack)
            #expect(other.file == b && other.viewer?.currentLine == 1)
            panel.goForward()
            panel.showFile(b)
            await panel.history.task?.value
            await panel.viewer?.finishLoading()
            #expect(panel.file == b && !panel.canGoForward)
        }
    }

    @Test func invalidLocationsAreSkippedAndPositionsAreBounded() async throws {
        try await withFixture { box in
            for name in ["A", "B", "C", "D"] { try box.write(name, String(repeating: "内容\n", count: 100)) }
            let session = try await box.session(trusted: false), panel = box.window(session)
            defer { panel.close() }
            for name in ["A", "B", "C", "D"] {
                panel.showFile(session.path + "/" + name)
                await panel.viewer?.finishLoading()
                panel.viewer?.scrolled(80)
            }
            try FileManager.default.moveItem(atPath: session.path + "/C", toPath: session.path + "/改名")
            try FileManager.default.removeItem(atPath: session.path + "/B")
            try box.write("A", "变更后\n第二行")
            panel.goBack()
            await panel.history.task?.value
            #expect(panel.file == session.path + "/A" && !panel.canGoBack && panel.canGoForward)
            #expect(panel.viewer?.currentLine == 2 && panel.history.notice?.contains("跳过") == true)
            if case let .text(content, _) = panel.viewer?.state { #expect(content.text == "变更后\n第二行") }
            else { Issue.record("未载入外部更新") }
            panel.goForward()
            await panel.history.task?.value
            try FileManager.default.removeItem(atPath: session.path + "/A")
            try FileManager.default.createSymbolicLink(atPath: session.path + "/A", withDestinationPath: session.path + "/D")
            panel.goBack()
            await panel.history.task?.value
            #expect(panel.file == session.path + "/D" && panel.history.notice?.contains("跳过") == true)
            for line in 1...62 {
                panel.showFile(try FileOpening.prepare(.init(path: "D", line: line), root: session.path))
            }
            #expect(panel.history.back.count == 49 && panel.history.back.first?.line == 13)
            panel.goBack()
            await panel.history.task?.value
            #expect(panel.viewer?.currentLine == 61 && session.recentFiles.first?.line == 62)
        }
    }
}

extension ProjectWindows {
    @Test func stagedAndUnstagedDoNotShareLineNumbers() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a.txt", "原始\n保留\n")
            try await box.commit("记录变更前内容")
            try box.write("a.txt", "暂存\n保留\n")
            try await box.git("add", "a.txt")
            try box.write("a.txt", "新行\n未暂存\n保留\n")
            let session = try await box.session(), panel = box.window(session)
            defer { panel.close() }
            let path = session.path + "/a.txt"
            panel.showFile(path)
            await panel.viewer?.finishLoading()
            let staged = try #require(panel.fileChanges.first)
            let unstaged = try #require(panel.fileChanges.last)
            #expect(staged.area == .staged && unstaged.area == .unstaged)
            #expect(!panel.mapsToWorktree(staged) && panel.mapsToWorktree(unstaged))
            panel.review(staged)
            await panel.changes.finishLoading()
            #expect(panel.changes.change == staged)
            panel.show(unstaged)
            await panel.changes.finishLoading()
            guard case let .text(content, _, _) = panel.changes.state else { Issue.record("无差异"); return }
            let line = try #require(content.diff?.first { $0.new == 2 })
            let removed = try #require(content.diff?.first { $0.kind == .removed })
            #expect(removed.new == nil)
            panel.viewSource(unstaged, line: removed)
            await panel.history.task?.value
            #expect(panel.viewer?.jump?.highlight == false)
            panel.goBack()
            await panel.history.task?.value
            #expect(panel.changes.change == unstaged)
            panel.goBack()
            await panel.history.task?.value
            #expect(panel.changes.change == staged)
            panel.goForward()
            await panel.history.task?.value
            #expect(panel.changes.change == unstaged)
            try box.write("a.txt", "外部修改\n第二行不同\n")
            panel.viewSource(unstaged, line: line)
            await panel.history.task?.value
            #expect(panel.view == .git && panel.history.notice != nil)
            panel.showFile(path)
            await panel.viewer?.finishLoading()
            try box.write("a.txt", "暂存\n保留\n")
            await session.reload(.status)
            panel.goBack()
            await panel.history.task?.value
            #expect(panel.history.notice?.contains("跳过") == true)
            #expect(panel.view == .git && panel.changes.change == staged)
            #expect(session.status?.changes == [staged] && session.activity == nil)
        }
    }

    @Test func reviewMergeRestoresParentAndIgnoresHistoricalLines() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("说明.md", "# 标题\n\n第三行\n")
            try await box.commit("起点")
            try await box.git("checkout", "-q", "-b", "side")
            try box.write("附录", "主题\n")
            try await box.commit("添加附录")
            try await box.git("checkout", "-q", "main")
            try box.write("说明.md", "# 标题\n\n修改第三行\n")
            try await box.commit("编辑说明")
            try await box.git("merge", "-q", "--no-ff", "side", "-m", "合并")
            let session = try await box.session(trusted: false), panel = box.window(session)
            defer { panel.close() }
            panel.show(.log)
            let log = panel.log
            log.reload()
            await log.finishLoading()
            let commit = try #require(log.rows.first?.commit)
            try #require(commit.parents.count == 2)
            log.select(commit.id)
            await log.finishLoading()
            log.compare(with: commit.parents[1])
            await log.finishLoading()
            let change = try #require(log.files.first)
            log.select(change)
            await log.finishLoading()
            guard case let .text(content, _, _) = log.diff else { Issue.record("合并差异未载入"); return }
            let line = try #require(content.diff?.first { $0.kind == .added })
            #expect(line.new == 3 && change.path == "说明.md")
            log.position.scrolled(2)
            panel.viewSource(change, line: line, historical: true)
            await panel.history.task?.value
            #expect(panel.viewer?.currentLine == 1 && panel.viewer?.jump?.highlight == false)
            #expect(panel.view == .files && panel.fileChanges.isEmpty)
            panel.goBack()
            await panel.history.task?.value
            await log.finishLoading()
            #expect(panel.view == .git && panel.section == .log && log.selection == commit.id)
            #expect(log.file == change && log.parent == commit.parents[1] && log.position.jump.line == 2)
            panel.goBack()
            await panel.history.task?.value
            await log.finishLoading()
            #expect(log.parent == commit.parents[0] && log.file == nil)
            panel.goForward()
            await panel.history.task?.value
            await log.finishLoading()
            #expect(log.parent == commit.parents[1] && log.file == change)
            #expect(session.status == nil && !session.isTrusted && box.prompts.isEmpty)
        }
    }
}

extension ProjectWindows {
    @Test func treeArrowPreviewAndConfirmationKeys() async throws {
        try await withFixture { box in
            for name in ["A", "B", "C"] { try box.write(name, String(repeating: name + "\n", count: 160)) }
            let session = try await box.session(trusted: false)
            let (desk, _) = make(box)
            let id = desk.open(.project(ProjectPane(path: session.path, view: .files)))
            let panel = try #require(desk.content(id) as? ProjectPanel)
            let window = try #require(panel.view.window), model = panel.model
            let files = try #require(panel.container.regions[.files])
            let a = session.path + "/A", b = session.path + "/B"
            model.showFile(try FileOpening.prepare(.init(path: "A", line: 80), root: session.path))
            @MainActor func list(in root: NSView) -> NSTableView? {
                if let table = root as? NSTableView { return table }
                for child in root.subviews { if let table = list(in: child) { return table } }
                return nil
            }
            try await wait { window.layoutIfNeeded(); return list(in: files)?.selectedRow == 0 && codeInRegion(files)?.topLine == 80 }
            let table = try #require(list(in: files))
            try #require(window.makeFirstResponder(table))
            @MainActor func press(_ key: String, _ code: UInt16) throws {
                let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                    isARepeat: false, keyCode: code))
                window.sendEvent(event)
                window.layoutIfNeeded()
            }
            try press("\u{F701}", 125)
            try await wait(.seconds(2)) { model.preview?.path == b }
            #expect(model.file == a && session.recentFiles.map(\.path) == ["A"])
            try press("\u{1b}", 53)
            try await wait(.seconds(2)) {
                window.layoutIfNeeded()
                return model.preview == nil && table.selectedRow == 0 && codeInRegion(files)?.topLine == 80
            }
            try press("\u{F701}", 125)
            try await wait(.seconds(2)) { model.preview?.path == b }
            try press("\r", 36)
            try await wait(.seconds(2)) { model.preview == nil && model.file == b && session.recentFiles.first?.path == "B" }
            #expect(model.history.back.count == 1 && model.history.back.first?.line == 80)

            window.setContentSize(NSSize(width: 434, height: 640))
            window.layoutIfNeeded()
            model.locateCurrentFile()
            try await wait { window.layoutIfNeeded(); return files.bounds.width == 420 && list(in: files)?.selectedRow == 1 }
            let narrow = try #require(list(in: files))
            try #require(window.makeFirstResponder(narrow))
            try press("\u{F701}", 125)
            try await wait(.seconds(2)) {
                window.layoutIfNeeded()
                guard model.preview?.path == session.path + "/C", let code = codeInRegion(files) else { return false }
                return code.convert(code.bounds, to: files).minX >= narrow.convert(narrow.visibleRect, to: files).maxX
            }
            #expect(model.file == b && model.fileList.isOpen && model.history.back.count == 1)
            try press("\u{1b}", 53)
            try await wait { window.layoutIfNeeded(); return model.preview == nil && narrow.selectedRow == 1 }
            #expect(model.file == b && session.recentFiles.map(\.path) == ["B", "A"])
            await desk.shutdown()
        }
    }
}
