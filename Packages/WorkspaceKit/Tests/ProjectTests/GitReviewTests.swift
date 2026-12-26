import AppKit
import GitKit
@testable import ProjectKit
import SwiftUI
import Testing
import WorkspaceCore

@Suite @MainActor struct GitReview {
    @Test func closedPanelsReleaseStatusObservers() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            let session = try await box.session()
            let existing = Set(session.statusObservers.keys)
            for _ in 0..<100 {
                let panel = box.window(session, ProjectPane(path: session.path, view: .git))
                #expect(session.statusObservers[ObjectIdentifier(panel.changes)] != nil)
                panel.close()
                try #require(Set(session.statusObservers.keys) == existing)
            }
        }
    }

    @Test func highlightsKeepOffsetsAndMergeAdjacentTokens() {
        func marks(_ before: String, _ after: String) -> [[String]] {
            var diff = GitDiff()
            diff.lines = [.init(kind: .removed, old: 1, text: before), .init(kind: .added, new: 1, text: after)]
            let layout = DiffLayout(diff)
            return [before, after].enumerated().map { row, text in
                (layout.highlights[row] ?? []).map { (text as NSString).substring(with: $0) }
            }
        }
        #expect(marks("🌱 let a = 1;", "🌱 let b = \"A.swift\";") == [["a", "1"], ["b", "\"A.swift\""]])
        #expect(marks("f()", "f(你好)") == [[], ["你好"]])
        #expect(marks("f(你好)", "f()") == [["你好"], []])
        #expect(marks("abc", "def") == [[], []])
        #expect(marks("no change", "no change") == [[], []])
    }

    @Test func threeFilesAndFiftySelections() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            let session = try await box.session(), panel = box.window(session)
            defer { panel.close() }
            panel.reviewChanges()
            #expect(panel.changes.change == nil && panel.selectedChange == nil)
            for name in ["A/Test", "B/Test", "C/Other"] { try box.write(name, "old \(name)\n") }
            try await box.commit("first")
            for name in ["A/Test", "B/Test", "C/Other"] { try box.write(name, "new \(name)\n") }
            try await box.git("add", "C/Other")
            try box.write("D", "fourth\n")
            await session.reload(.all)
            let selection = session.commit.selection
            panel.reviewChanges()
            for (i, name) in ["A/Test", "B/Test", "C/Other"].enumerated() {
                if i > 0 { #expect(panel.moveInReview(1)) }
                await panel.changes.finishLoading()
                #expect(panel.selectedChange?.path == name)
                #expect(panel.changes.state.content?.firstAddition?.text == "new \(name)")
            }
            panel.changeFilter = "test"
            #expect(panel.adjacentChange(-1)?.path == "B/Test")
            #expect(panel.moveInReview(1))
            #expect(panel.selectedChange?.path == "A/Test")
            #expect(panel.adjacentChange(1)?.path == "B/Test")
            panel.changeFilter = "missing"
            #expect(panel.adjacentChange(1) == nil)
            panel.changeFilter = ""
            let files = try #require(session.status?.changes)
            try #require(files.count == 4)
            for index in 0..<50 {
                panel.show(files[index % 4])
                if index.isMultiple(of: 4) { try await Task.sleep(for: .milliseconds(2)) }
            }
            await panel.changes.finishLoading()
            try await Task.sleep(for: .milliseconds(80))
            #expect(panel.selectedChange == files[1].id && panel.changes.change == files[1])
            let row = try #require(panel.changes.state.content?.firstAddition)
            #expect(row.new == 1 && row.text == "new \(files[1].path)")
            #expect(session.commit.selection == selection && box.prompts.isEmpty)
            try FileManager.default.removeItem(at: box.project.appendingPathComponent(".git"))
            await session.reload(.all)
            #expect(panel.changes.change == nil && panel.changes.state.content == nil)
        }
    }

    @Test func exactSidesAndDeletedFiles() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a", "base\nsame\n")
            try box.write("removed", "gone\n")
            try await box.commit("base")
            try box.write("a", "index\nsame\n")
            try await box.git("add", "a")
            try box.write("a", "extra\nworking\nsame\n")
            try FileManager.default.removeItem(at: box.project.appendingPathComponent("removed"))
            let session = try await box.session(), panel = box.window(session)
            defer { panel.close() }
            panel.reviewChanges()
            let changes = try #require(session.status?.changes)
            for (area, path, old, expected, number) in [
                (GitFileChange.Area.staged, "a", false, "index\nsame\n", 1),
                (.staged, "a", true, "base\nsame\n", 1),
                (.unstaged, "a", true, "index\nsame\n", 1),
                (.unstaged, "removed", true, "gone\n", 1)
            ] {
                let change = try #require(changes.first { $0.area == area && $0.path == path })
                panel.show(change)
                await panel.changes.finishLoading()
                let content = try #require(panel.changes.state.content)
                let line = try #require(old ? content.firstRemoval : content.firstAddition)
                panel.openReviewLine(line, in: change, content: content, historical: false)
                await panel.history.task?.value
                #expect(panel.reviewSource?.path == path && panel.reviewSource?.content.text == expected)
                #expect(panel.reviewSource?.jump.line == number && panel.canGoBack)
                panel.goBack()
                #expect(panel.reviewSource == nil && panel.changes.state.content === content && panel.changes.change == change)
            }
            let current = try #require(changes.first { $0.path == "a" && $0.area == .unstaged })
            panel.show(current)
            await panel.changes.finishLoading()
            let content = try #require(panel.changes.state.content)
            let line = try #require(content.diff?.first { $0.new == 2 })
            panel.openReviewLine(line, in: current, content: content, historical: false)
            await panel.history.task?.value
            #expect(panel.viewer?.currentLine == 2 && panel.viewer?.path == session.path + "/a")
            panel.goBack()
            await panel.history.task?.value
            await panel.changes.finishLoading()
            let before = try #require(panel.changes.state.content)
            try box.write("a", "extra\nworking\nexternally changed\n")
            panel.openReviewLine(line, in: current, content: before, historical: false)
            await panel.history.task?.value
            #expect(panel.view == .git && panel.history.notice != nil)
            try await wait { panel.changes.state.content?.text.contains("externally changed") == true }
            #expect(session.recentFiles.count == 1 && box.prompts.isEmpty)
        }
    }

    @Test func mergeComparisonAndFilterRestoration() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a", "parent\n")
            try await box.commit("initial")
            try await box.git("switch", "-qc", "side")
            try box.write("b", "topic\n")
            try await box.commit("side")
            try await box.git("switch", "-q", "main")
            try box.write("a", "child\n")
            try await box.commit("main")
            try await box.git("merge", "-q", "--no-ff", "side", "-m", "join")
            try box.write("a", "different\n")
            let session = try await box.session(), panel = box.window(session)
            defer { panel.close() }
            panel.reviewChanges()
            await panel.changes.finishLoading()
            let working = panel.changes.state.content
            panel.show(.log)
            let log = panel.log
            log.reload()
            await log.finishLoading()
            let merge = try #require(log.rows.first?.commit)
            try #require(merge.parents.count == 2)
            log.select(merge.id)
            await log.finishLoading()
            log.compare(with: merge.parents[1])
            await log.finishLoading()
            let change = try #require(log.files.first)
            log.select(change)
            await log.finishLoading()
            let content = try #require(log.diff.content)
            for (line, expected) in [(content.firstAddition, "child\n"), (content.firstRemoval, "parent\n")] {
                panel.openReviewLine(try #require(line), in: change, content: content, historical: true)
                await panel.history.task?.value
                #expect(panel.reviewSource?.content.text == expected && panel.reviewSource?.jump.line == 1)
                panel.goBack()
                #expect(log.diff.content === content && log.parent == merge.parents[1])
            }
            log.position.scrolled(2)
            log.query.scope = .ref("refs/heads/side")
            log.query.text = String(merge.id.prefix(9))
            log.reload()
            await log.finishLoading()
            #expect(log.rows.isEmpty && log.selection == nil)
            log.query.scope = .head
            log.query.author = "Nobody"
            log.reload()
            await log.finishLoading()
            #expect(log.rows.isEmpty)
            log.query.author = "测试"
            log.query.text = "join"
            log.reload()
            await log.finishLoading()
            #expect(log.selection == merge.id && log.parent == merge.parents[1] && log.file == change)
            #expect(log.diff.content?.firstAddition?.text == "child" && log.position.line == 2)
            panel.show(.changes)
            #expect(panel.changes.state.content === working && working?.firstAddition?.text == "different")
        }
    }
}

extension GitReview {
    private func panes(_ view: NSView) -> [CodeContainer] {
        if let code = view as? CodeContainer { return [code] }
        return view.subviews.flatMap { panes($0) }
    }

    @Test func hunksColumnsAndReturn() async throws {
        try await withFixture { box in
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
            let path = "Sources/Route.swift"
            try box.write(path, route)
            try box.write("Tests/RouteTests.swift", "let expected = 1\n")
            try await box.commit("路线")
            try box.write(path, route.replacing("[Point]", with: "[RouteStop]\n    let isLoop: Bool").replacing("loop: false", with: "loop: isLoop"))
            try box.write("Tests/RouteTests.swift", "let expected = 2\n")
            try box.write("Docs/Routes.md", "# Routes\n")
            try await box.git("add", "Docs/Routes.md")
            let session = try await box.session(), panel = box.window(session)
            defer { panel.close() }
            panel.reviewChanges()
            await panel.changes.finishLoading()
            let change = try #require(panel.changes.change)
            try #require(change.path == path)
            let content = try #require(panel.changes.state.content)
            let layout = try #require(content.layout)
            let lines = try #require(content.diff)
            try #require(layout.hunks.count == 2)
            let added = try #require(lines.firstIndex { $0.kind == .added })
            let mark = try #require(content.highlights[added]?.first)
            #expect((content.text as NSString).substring(with: mark) == "RouteStop")
            let position = panel.changes.position
            position.moveHunk(1)
            #expect(position.jump.line == layout.hunks[1] && position.activeHunk == 1)
            position.moveHunk(-1)
            #expect(position.jump.line == 1)
            let holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 510), styleMask: [.borderless], backing: .buffered, defer: true)
            let hosting = NSHostingView(rootView: ProjectGitView(model: panel))
            holder.contentView = hosting
            defer { holder.contentView = nil }
            @MainActor func render(_ name: String, width: CGFloat, count: Int, dark: Bool = false) async throws {
                holder.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                holder.setContentSize(NSSize(width: width, height: 510))
                try await wait {
                    holder.layoutIfNeeded()
                    return panes(hosting).count == count && abs(hosting.frame.width - width) < 1
                }
                try await Task.sleep(for: .milliseconds(55))
                hosting.layoutSubtreeIfNeeded()
                let image = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: image)
                if let directory = ProcessInfo.processInfo.environment["WORKSPACE_REVIEW_IMAGES"] {
                    let url = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
                    try image.representation(using: .png, properties: [:])?.write(to: url)
                }
            }
            try await render("unified", width: 1100, count: 1)
            let unified = try #require(panes(hosting).first)
            let gutter = try #require(unified.subviews.compactMap { $0 as? CodeGutter }.first)
            let y = CGFloat(added) * CodeContainer.lineHeight + 2
            #expect(gutter.target(at: .init(x: 5, y: y)) == nil)
            #expect(gutter.target(at: .init(x: 30, y: y))?.new == 3)
            #expect(gutter.target(at: .init(x: 5, y: CodeContainer.lineHeight + 2))?.new == nil)
            position.prefersSplit = true
            try await render("columns", width: 1100, count: 2, dark: true)
            let pair = try #require(position.columns)
            let left = try #require(pair.left.diff), right = try #require(pair.right.diff)
            #expect(left.count == right.count && left.allSatisfy { $0.new == nil } && right.allSatisfy { $0.old == nil })
            #expect(left.compactMap(\.old) == lines.compactMap(\.old) && right.compactMap(\.new) == lines.compactMap(\.new))
            let row = pair.split[added] - 1
            #expect(left[row].old == 3 && right[row].new == 3 && left[row + 1].old == nil && right[row + 1].new == 4)
            try #require(panes(hosting).allSatisfy { $0.bounds.width > 300 && $0.bounds.height > 200 })
            position.moveHunk(1)
            let old = try #require(left.last { $0.kind == .removed })
            panes(hosting)[0].onOpenLine?(old)
            await panel.history.task?.value
            #expect(panel.reviewSource?.jump.line == old.old && panel.reviewSource?.content.text == route)
            try await render("source", width: 1100, count: 1)
            panel.goBack()
            try await render("narrow", width: 420, count: 1)
            #expect(position.line == layout.hunks[1] && position.prefersSplit && panel.reviewSource == nil)
            try await render("restored", width: 1100, count: 2)
        }
    }

    @Test func renamedBinaryAndLongLines() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            let original = "original\n" + String(repeating: "unchanged\n", count: 20)
            try box.write("old name", original)
            try await box.commit("base")
            try await box.git("mv", "old name", "new name")
            try box.write("new name", original.replacing("original", with: "updated"))
            try await box.git("add", "new name")
            try box.write("binary", "\0no text")
            try box.write("long", String(repeating: "1", count: 8000) + "\n")
            let session = try await box.session(), panel = box.window(session)
            defer { panel.close() }
            panel.reviewChanges()
            await panel.changes.finishLoading()
            let rename = try #require(panel.changes.change)
            let content = try #require(panel.changes.state.content)
            panel.changeFilter = "old"
            #expect(panel.visibleChanges(in: .staged, status: try #require(session.status)) == [rename])
            panel.openReviewLine(try #require(content.firstRemoval), in: rename, content: content, historical: false)
            await panel.history.task?.value
            #expect(panel.reviewSource?.path == "old name" && panel.reviewSource?.content.text == original)
            panel.goBack()
            panel.changeFilter = ""
            #expect(panel.moveInReview(1))
            await panel.changes.finishLoading()
            guard case .message(let note) = panel.changes.state else { Issue.record("未标明二进制文件"); return }
            #expect(note.contains("二进制"))
            #expect(panel.moveInReview(1))
            await panel.changes.finishLoading()
            #expect(panel.changes.state.content?.text.contains("此行过长") == true)
        }
    }
}

extension GitReview {
    @Test func scrollAndRefreshKeepTheVisibleLine() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a", (1...200).map { "original \($0)\n" }.joined())
            try await box.commit("first")
            let new = (1...200).map { "edited \($0)\n" }.joined()
            try box.write("a", new)
            let session = try await box.session(), panel = box.window(session)
            defer { panel.close() }
            panel.reviewChanges()
            await panel.changes.finishLoading()
            let position = panel.changes.position
            position.prefersSplit = true
            let holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 480), styleMask: [.borderless], backing: .buffered, defer: true)
            let hosting = NSHostingView(rootView: ProjectGitView(model: panel))
            holder.contentView = hosting
            defer { holder.contentView = nil }
            try await wait { holder.layoutIfNeeded(); return panes(hosting).count == 2 }
            try await Task.sleep(for: .milliseconds(55))
            let views = panes(hosting)
            try #require(views.count == 2)
            views[1].scroll(toLine: 105)
            views[1].onScroll?(views[1].topLine)
            #expect(views[0].topLine == 105 && position.line == 105)
            views[0].scroll(toLine: 84)
            views[0].onScroll?(views[0].topLine)
            #expect(views[1].topLine == 84)
            let old = try #require(views[0].textView.lines?[83])
            views[0].onOpenLine?(old)
            await panel.history.task?.value
            try await wait { holder.layoutIfNeeded(); return panes(hosting).count == 1 }
            #expect(panel.reviewSource?.jump.line == 83)
            panel.goBack()
            try await wait { holder.layoutIfNeeded(); return panes(hosting).count == 2 && panes(hosting).allSatisfy { $0.topLine == 84 } }
            position.prefersSplit = false
            try await wait { holder.layoutIfNeeded(); return panes(hosting).count == 1 }
            position.scrolled(285)
            try box.write("a", "inserted before\n" + new)
            try await wait { panel.changes.state.content?.text.contains("inserted before") == true }
            #expect(position.line == 286 && panel.changes.state.content?.diff?[285].text == "edited 84")
        }
    }

    @Test func expandedPreviewDoesNotReplaceLaterSelection() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("big", (1...25_000).map { "item \($0)\n" }.joined())
            try box.write("small", "final selection\n")
            let session = try await box.session(), panel = box.window(session)
            defer { panel.close() }
            panel.reviewChanges()
            let viewer = panel.changes
            await viewer.finishLoading()
            guard case let .text(first, _, limited) = viewer.state else { Issue.record("缺少预览"); return }
            #expect(limited && first.lineCount == 12_000)
            viewer.position.scrolled(27)
            viewer.loadAll()
            await viewer.finishLoading()
            guard case let .text(full, _, truncated) = viewer.state else { Issue.record("缺少扩大后的内容"); return }
            #expect(!truncated && full.lineCount == 25_001 && viewer.position.line == 27)
            viewer.loadAll()
            try await Task.sleep(for: .milliseconds(4))
            #expect(panel.moveInReview(1))
            await viewer.finishLoading()
            try await Task.sleep(for: .milliseconds(150))
            #expect(viewer.change?.path == "small" && viewer.state.content?.firstAddition?.text == "final selection")
            #expect(viewer.position.line == 1 && !viewer.position.expanded)
        }
    }
}
