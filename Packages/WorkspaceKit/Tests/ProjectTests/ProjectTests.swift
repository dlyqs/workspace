import AppKit
import GitKit
@testable import ProjectKit
import SwiftUI
import Testing
import WorkspaceCore

/// 临时项目。只操作测试仓库，不读取用户的 Git 设置。
@MainActor final class Fixture {
    let root: URL
    let client: GitClient
    let library: ProjectLibrary
    let project: URL
    var prompts: [OperationPrompt] = []

    init(projectName: String = "示例项目") async throws {
        let temporary = realpath(NSTemporaryDirectory(), nil)!
        defer { free(temporary) }
        root = URL(fileURLWithPath: String(cString: temporary)).appendingPathComponent("ws-project-\(UUID().uuidString)")
        project = root.appendingPathComponent(projectName)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "[user]\nname = 测试\nemail = t@example.com\n[init]\ndefaultBranch = main\n".write(to: root.appendingPathComponent(".gitconfig"), atomically: true, encoding: .utf8)
        let resolver = ExecutableResolver()
        client = GitClient(executable: resolver.resolve("git")!, searchPath: resolver.searchPath,
                           inherited: ["HOME": root.path, "XDG_CONFIG_HOME": root.path])
        library = ProjectLibrary(paths: AppPaths(root: root.appendingPathComponent("support")), client: client)
    }

    func git(_ arguments: String...) async throws { try await client.run(arguments, in: project, access: .write) }
    func write(_ path: String, _ text: String) throws {
        let url = project.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    func commit(_ message: String) async throws {
        try await git("add", "-A")
        try await git("commit", "-q", "--allow-empty", "-m", message)
    }

    func session(trusted: Bool = true) async throws -> ProjectSession {
        let session = try #require(library.open(project.path))
        try await wait { session.isLoaded }
        if trusted {
            session.trust()
            try await wait { session.status != nil }
        }
        return session
    }

    func window(_ session: ProjectSession, _ pane: ProjectPane? = nil, open: @escaping @MainActor (ProjectPane) -> Void = { _ in }) -> ProjectWindowModel {
        ProjectWindowModel(session: session, pane: pane ?? ProjectPane(path: session.path), library: library, host: ProjectWindowHost(
            present: { [weak self] in self?.prompts.append($0) }, open: open, openTerminal: { _ in }, openExternally: { _ in },
            confirmLink: { _, _ in }, changed: {}))
    }

    func actions(_ session: ProjectSession) -> GitActions { GitActions(session: session) { [weak self] in self?.prompts.append($0) } }

    /// 等到确认框出现并确认。
    func confirm(_ session: ProjectSession, _ change: (OperationPrompt) -> Void = { _ in }) async throws {
        await session.finishOperation()
        let last = prompts.popLast()
        let prompt = try #require(last, "\(session.notice?.title ?? "没有确认框")")
        change(prompt)
        prompt.perform(prompt)
        await session.finishOperation()
    }
}

@MainActor func wait(_ limit: Duration = .seconds(8), sourceLocation: SourceLocation = #_sourceLocation, until done: () -> Bool) async throws {
    let deadline = ContinuousClock.now + limit
    while !done() {
        try #require(ContinuousClock.now < deadline, "等待超时", sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor func withFixture(_ body: (Fixture) async throws -> Void) async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try await body(fixture)
}

@Suite @MainActor struct Sessions {
    @Test func externalChangesAreNoticed() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a.txt", "1\n")
            try await box.commit("init")
            let session = try await box.session()
            #expect(session.snapshot.branch == "main" && session.status?.changes.isEmpty == true)
            // 在终端里切换分支、修改文件和新建目录。
            try await box.git("switch", "-q", "-c", "外部分支")
            try await wait { session.snapshot.branch == "外部分支" }
            try box.write("a.txt", "2\n")
            try await wait { session.status?.changes.map(\.path) == ["a.txt"] }
            try box.write("sub/b.txt", "x")
            try await wait { session.tree.rows.map(\.entry.name) == ["sub", "a.txt"] }
            #expect(session.commit.selection.isEmpty)
        }
    }

    @Test func plainFolderBecomesARepository() async throws {
        try await withFixture { box in
            try box.write("a.txt", "1\n")
            let session = try await box.session(trusted: false)
            #expect(session.repository == nil && session.problem == nil)
            try await box.git("init", "-q")
            try await wait { session.repository != nil && session.snapshot.branch == "main" }
        }
    }

    /// 仓库被删除后退回普通文件夹，重新初始化后恢复。
    @Test func removedRepositoryFallsBackToFiles() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a.txt", "1\n")
            let session = try await box.session(), window = box.window(session)
            #expect(window.view == .terminal && window.availableViews == [.terminal, .files, .git])
            window.select(.git)
            #expect(window.view == .git && window.branch == "main")
            // 仍在识别仓库时保留上次的视图。
            let restored = box.window(session, ProjectPane(path: session.path, view: .git, isPinned: true))
            #expect(restored.view == .git)
            try FileManager.default.removeItem(at: box.project.appendingPathComponent(".git"))
            try await wait { window.availableViews == [.terminal, .files] }
            #expect(window.view == .files && restored.view == .files && window.branch == nil && session.status == nil)
            try await box.git("init", "-q")
            try await wait { window.view == .git && restored.view == .git }
        }
    }

    /// 未信任的项目可以看文件、日志和分支，不能读取变更或执行写操作。
    @Test func untrustedProjectsStayRestricted() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a.txt", "1\n")
            try await box.commit("init")
            try box.write("a.txt", "2\n")
            let session = try await box.session(trusted: false), window = box.window(session)
            window.show(.changes)
            await session.reload(.all)
            #expect(window.view == .git && session.status == nil && !session.isReady && !window.actions.canCommit)
            window.log.reload()
            await window.log.finishLoading()
            #expect(window.log.rows.count == 1)
            window.actions.requestTrust()
            try await box.confirm(session)
            try await wait { session.status?.changes.count == 1 }
        }
    }

    @Test func trustAndExpansionPersist() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("目录/深/f.txt", "1\n")
            let session = try await box.session(trusted: false)
            #expect(session.status == nil && !session.isReady)
            await session.tree.reveal(box.project.path + "/目录/深/f.txt")
            #expect(session.tree.rows.map(\.entry.name) == ["目录", "深", "f.txt"])
            let actions = box.actions(session)
            actions.requestTrust()
            try await box.confirm(session)
            try await wait { session.status != nil }

            let reopened = ProjectLibrary(paths: AppPaths(root: box.root.appendingPathComponent("support")), client: box.client)
            let second = try #require(reopened.open(box.project.path))
            #expect(second !== session && second.isTrusted)
            try await wait { second.tree.rows.count == 3 }
            // 同一个库中重复打开得到同一会话。
            #expect(reopened.open(box.project.path + "/") === second)
            #expect(reopened.open(box.root.path + "/不存在") == nil)
        }
    }

    @Test func treeHandlesLinksAndUnreadableRoots() async throws {
        try await withFixture { box in
            try FileManager.default.createSymbolicLink(at: box.project.appendingPathComponent("loop"), withDestinationURL: box.project)
            try box.write("文件 10", ""); try box.write("文件 9", "")
            let rows = try #require(FileTreeModel.read(box.project.path))
            #expect(rows.map(\.name) == ["loop", "文件 9", "文件 10"] && rows[0].isLink && !rows[0].isDirectory)
            #expect(FileTreeModel.read(box.root.path + "/none") == nil)
        }
    }
}

@Suite @MainActor struct Workflows {
    @Test func selectionFollowsStatus() {
        let model = CommitModel()
        func change(_ area: GitFileChange.Area, _ path: String) -> GitFileChange { GitFileChange(area: area, kind: .modified, path: path) }
        var status = GitStatus()
        status.changes = [change(.staged, "p"), change(.unstaged, "p"), change(.unstaged, "w"), change(.staged, "s")]
        model.reconcile(status)
        // 默认只勾选已暂存的内容。
        #expect(Set(model.selected(in: status).map(\.id)) == [.init(area: .staged, path: "p"), .init(area: .staged, path: "s")])
        #expect(model.partialPaths == ["p"])
        model.set(change(.staged, "p"), selected: false)
        model.set(change(.unstaged, "p"), selected: true)
        #expect(model.selection.contains(.init(area: .staged, path: "p")) && model.partialPaths.isEmpty)
        model.set(change(.staged, "p"), selected: false)
        #expect(!model.selection.contains(.init(area: .unstaged, path: "p")))
        // 用户取消的勾选在刷新后保持。
        model.reconcile(status)
        #expect(model.selected(in: status).map(\.path) == ["s"])
        status.changes.removeAll { $0.path == "s" }
        model.reconcile(status)
        #expect(model.selection.isEmpty)
    }

    @Test func commitPushAndRetry() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a", "1\n")
            try await box.commit("init")
            let bare = box.root.appendingPathComponent("remote.git")
            try await box.git("init", "-q", "--bare", bare.path)
            try await box.git("remote", "add", "origin", bare.path)
            let session = try await box.session(), actions = box.actions(session)
            actions.push()
            await session.finishOperation()
            #expect(box.prompts.last?.facts.contains { $0.value == "origin/main（新建）" } == true)
            try await box.confirm(session)
            #expect(session.snapshot.currentRef?.upstream == "refs/remotes/origin/main", "\(session.notice?.details ?? "")")

            try box.write("a", "2\n")
            try await wait { session.status?.changes.count == 1 }
            #expect(!actions.canCommit)
            session.commit.set(session.status!.changes[0], selected: true)
            session.commit.message = "第二次"
            // 远端拒绝推送时，提交保留，只需重试推送。
            let hook = bare.appendingPathComponent("hooks/pre-receive")
            try "#!/bin/sh\necho 服务器拒绝; exit 1\n".write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
            let initial = try #require(session.snapshot.head)
            actions.commitAndPush()
            try await box.confirm(session) {
                #expect($0.review?.push?.destination == "origin/main")
            }
            let saved = try #require(session.snapshot.head)
            #expect(initial != saved && session.notice?.title.contains(saved.prefix(8)) == true)
            #expect(try await box.client.run(["rev-parse", "main"], in: bare, access: .read).line == initial)
            #expect(session.notice?.recovery?.title == "重试推送")
            #expect(session.commit.message.isEmpty && session.snapshot.currentRef?.ahead == 1)
            #expect(session.notice?.title.hasPrefix("提交已完成，推送失败") == true && session.notice?.recovery != nil)
            try FileManager.default.removeItem(at: hook)
            session.notice?.recovery?.perform()
            try await box.confirm(session)
            #expect(session.snapshot.currentRef?.ahead == 0 && session.notice?.level == .success)
            #expect(session.snapshot.head == saved)
            #expect(try await box.client.run(["rev-parse", "main"], in: bare, access: .read).line == saved)
            #expect(try await box.client.run(["rev-list", "--count", "main"], in: bare, access: .read).line == "2")

            // 消息在提交失败时保留。
            try box.write("a", "3\n")
            try await wait { session.status?.changes.count == 1 }
            session.commit.set(session.status!.changes[0], selected: true)
            session.commit.message = "不会丢失"
            let local = box.project.appendingPathComponent(".git/hooks/pre-commit")
            try "#!/bin/sh\nexit 1\n".write(to: local, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: local.path)
            actions.commit()
            try await box.confirm(session)
            #expect(session.commit.message == "不会丢失" && session.notice?.level == .problem)
        }
    }

    @Test func operationsCanBeCancelled() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a", "1\n")
            try await box.commit("init")
            let session = try await box.session(), actions = box.actions(session)
            try box.write("a", "2\n")
            try await box.git("add", "a")
            try await wait { session.commit.selection.count == 1 }
            let hook = box.project.appendingPathComponent(".git/hooks/pre-commit"), started = box.root.appendingPathComponent("started")
            try "#!/bin/sh\ntouch '\(started.path)'\nsleep 30\n".write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
            session.commit.message = "m"
            actions.commit()
            await session.finishOperation()
            let pending = box.prompts.popLast()
            let confirmation = try #require(pending)
            confirmation.perform(confirmation)
            try await wait { FileManager.default.fileExists(atPath: started.path) }
            #expect(session.activity == "正在提交" && !session.isReady)
            session.cancelOperation()
            await session.finishOperation()
            #expect(session.notice?.title.hasPrefix("已取消") == true && session.isReady)
            #expect(session.status?.changes(in: .staged).count == 1)
            #expect(!FileManager.default.fileExists(atPath: box.project.appendingPathComponent(".git/index.lock").path))
        }
    }

    @Test func conflictsAreGuidedToCompletion() async throws {
        try await withFixture { box in
            try await conflicted(box)
            let session = try await box.session(), actions = box.actions(session)
            let topic = try #require(session.snapshot.refs(.local).first { $0.shortName == "topic" })
            actions.integrate(.merge, topic)
            await session.finishOperation()
            #expect(box.prompts.last?.title == "将 topic 合并到当前分支 main？")
            try await box.confirm(session)
            #expect(session.notice?.level == .attention && GitText.operation(session.snapshot) == "正在将 topic 合并到 main")
            #expect(!session.canStartOperation && GitText.sides(session.snapshot).theirs == "并入的 topic")
            let change = try #require(session.status?.changes(in: .conflicted).first)
            let viewer = ChangeViewerModel(session: session)
            viewer.show(change)
            // 文件事件可能触发重新读取，以最终结果为准。
            try await wait { viewer.conflict != nil }
            #expect(viewer.conflict?.ours?.text.hasPrefix("main") == true && viewer.conflict?.theirs?.text.hasPrefix("topic") == true)
            // 仍有标记时先提醒。
            actions.markResolved(change)
            await session.finishOperation()
            let marker = box.prompts.popLast()
            #expect(marker?.title == "文件中仍有冲突标记")
            actions.resolve(change, using: .theirs)
            try await box.confirm(session)
            #expect(session.status?.changes(in: .conflicted).isEmpty == true)
            actions.continueOperation()
            try await box.confirm(session)
            #expect(session.snapshot.operation == nil && session.notice?.title == "合并已完成")

            actions.integrate(.merge, topic)
            await session.finishOperation()
            #expect(box.prompts.isEmpty && session.notice?.title == "main 已包含 topic 的全部提交")
        }
    }

    @Test func divergedPullOffersBothChoices() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a", "1\n")
            try await box.commit("init")
            try await box.git("branch", "remote-side")
            try await box.commit("local")
            try await box.git("switch", "-q", "remote-side")
            try await box.commit("remote")
            try await box.git("switch", "-q", "main")
            try await box.git("branch", "-u", "remote-side")
            let session = try await box.session(), actions = box.actions(session)
            actions.pull()
            try await box.confirm(session)
            let last = box.prompts.popLast()
            let prompt = try #require(last)
            #expect(prompt.title == "main 与 remote-side 已分叉" && prompt.confirm == "合并" && prompt.alternative?.title == "变基")
            prompt.alternative?.perform()
            try await box.confirm(session)
            #expect(session.snapshot.currentRef?.behind == 0 && session.notice?.title == "已变基到 remote-side")
        }
    }
}

/// main 与 topic 修改同一文件。
@MainActor private func conflicted(_ box: Fixture) async throws {
    try await box.git("init", "-q")
    try box.write("说明.md", "base\n")
    try await box.commit("初始提交")
    try await box.git("switch", "-q", "-c", "topic")
    try box.write("说明.md", "topic 的内容\n第二行\n")
    try await box.commit("topic 修改说明")
    try await box.git("switch", "-q", "main")
    try box.write("说明.md", "main 的内容\n第二行\n")
    try await box.commit("main 修改说明")
}

@Suite @MainActor struct Viewing {
    @Test func logPagesAndKeepsSelection() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            let stream = (0..<450).map { index in
                "commit refs/heads/main\nmark :\(index + 1)\ncommitter T <t@x> \(1_600_000_000 + index * 60) +0000\ndata \(String(index).utf8.count + 2)\nc \(index)\n"
                    + (index > 0 ? "from :\(index)\n" : "") + "\n"
            }.joined()
            try await box.client.run(["fast-import", "--quiet"], in: box.project, access: .write, input: Data(stream.utf8))
            let session = try await box.session(trusted: false), log = GitLogModel(session: session)
            log.reload()
            await log.finishLoading()
            #expect(log.rows.count == 200 && log.hasMore && log.rows[0].commit.subject == "c 449")
            log.loadMore()
            await log.finishLoading()
            log.loadMore()
            await log.finishLoading()
            #expect(log.rows.count == 450 && !log.hasMore && log.rows.allSatisfy { $0.graph?.column == 0 })
            let old = log.rows[300].id
            log.select(old)
            await log.finishLoading()
            #expect(log.details?.commit.id == old)

            try await box.git("symbolic-ref", "HEAD", "refs/heads/main")
            try await box.git("commit", "-q", "--allow-empty", "-m", "new")
            try await wait { session.snapshot.tips(.all) != [log.rows[0].id] }
            log.reload()
            await log.finishLoading()
            #expect(log.rows[0].commit.subject == "new" && log.selection == old && log.rows.count == 450)

            // 连续输入时只保留最后一次查询。
            for text in ["c 1", "c 12", "c 123"] { log.query.text = text; log.reload() }
            await log.finishLoading()
            #expect(log.rows.map(\.commit.subject) == ["c 123"] && log.rows[0].graph == nil && log.selection == nil)
            log.query.text = String(old.prefix(10))
            log.reload()
            await log.finishLoading()
            #expect(log.rows.map(\.id) == [old])
            log.retry()
            await log.finishLoading()
            #expect(log.rows.map(\.id) == [old] && !session.isTrusted)
        }
    }

    @Test func filesReloadAndRejectBinary() async throws {
        try await withFixture { box in
            try box.write("a.txt", "一\r\n二\u{2028}仍是第二行\n")
            try Data([0x7F, 0x45, 0, 1]).write(to: box.project.appendingPathComponent("bin"))
            try Data([0xC4, 0xE3, 0xBA, 0xC3]).write(to: box.project.appendingPathComponent("gbk.txt"))
            let session = try await box.session(trusted: false)
            let viewer = FileViewerModel(session: session, path: box.project.path + "/a.txt")
            @MainActor func text() -> CodeContent? { if case let .text(content, _) = viewer.state { content } else { nil } }
            await viewer.finishLoading()
            #expect(text()?.text == "一\n二␤仍是第二行\n" && text()?.lineCount == 3)
            try box.write("a.txt", "改动\n")
            try await wait { text()?.text == "改动\n" }
            viewer.show(box.project.path + "/gbk.txt")
            await viewer.finishLoading()
            #expect(text()?.text == "你好")
            viewer.show(box.project.path + "/bin")
            await viewer.finishLoading()
            guard case .message = viewer.state else { Issue.record("二进制文件不应显示为文本"); return }
            try box.write("bin", "修复后的内容")
            viewer.retry()
            await viewer.finishLoading()
            #expect(text()?.text == "修复后的内容")
            viewer.close()
        }
    }

    @Test func viewerFollowsStagingAndEdits() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a", "1\n")
            try await box.commit("init")
            try box.write("a", "2\n")
            let session = try await box.session(), viewer = ChangeViewerModel(session: session)
            viewer.show(try #require(session.status?.changes.first))
            @MainActor func text() -> String { if case let .text(content, _, _) = viewer.state { content.text } else { "" } }
            try await wait { text().contains("2") }
            // Git 状态不变而内容再次变化时，也要刷新差异。
            try box.write("a", "3\n")
            try await wait { text().contains("3") }
            try await box.git("add", "a")
            try await wait { session.status?.changes(in: .staged).count == 1 }
            viewer.statusChanged()
            #expect(viewer.change?.area == .staged)
            try await box.git("commit", "-q", "-m", "x")
            try await wait { session.status?.changes.isEmpty == true }
            viewer.statusChanged()
            #expect(viewer.change == nil)
            viewer.close()
        }
    }

    /// 离屏排版主要界面。设置 WORKSPACE_RENDER_DIR 可导出图片检查。
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func interfaceLaysOut(appearance: NSAppearance.Name) async throws {
        try await withFixture { box in
            try await conflicted(box)
            try await box.git("tag", "v1.0")
            try await box.git("branch", "clean", "main~1")
            try await box.git("switch", "-q", "clean")
            try box.write("源码/main.swift", (0..<30).map { "let value\($0) = \($0) // 说明" }.joined(separator: "\n") + "\n")
            try await box.commit("新增源码")
            try await box.git("switch", "-q", "main")
            try await box.git("merge", "-q", "--no-edit", "clean")
            try box.write("源码/main.swift", (0..<30).map { $0 == 4 ? "let changed = true" : "let value\($0) = \($0) // 说明" }.joined(separator: "\n") + "\n")
            try box.write("未跟踪.txt", "x\n")
            let session = try await box.session(), actions = box.actions(session)
            let window = box.window(session)
            @MainActor func render(_ name: String, _ size: NSSize, _ view: some View) async throws {
                let hosting = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
                hosting.frame = NSRect(origin: .zero, size: size)
                let holder = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: true)
                holder.isReleasedWhenClosed = false
                holder.appearance = NSAppearance(named: appearance)
                holder.contentView = hosting
                for _ in 0..<8 {
                    hosting.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(40))
                }
                let image = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: image)
                if let directory = ProcessInfo.processInfo.environment["WORKSPACE_RENDER_DIR"] {
                    let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(appearance == .aqua ? "light" : "dark").png")
                    try image.representation(using: .png, properties: [:])?.write(to: url)
                }
            }
            let log = GitLogModel(session: session)
            log.reload()
            await log.finishLoading()
            log.select(log.rows[0].id)
            await log.finishLoading()
            log.select(log.files.first)
            await log.finishLoading()
            #expect(log.rows.count == 5 && log.files.map(\.path) == ["源码/main.swift"])
            try await render("log-wide", NSSize(width: 1100, height: 640), GitLogView(model: log))
            try await render("log-narrow", NSSize(width: 480, height: 640), GitLogView(model: log))
            await session.tree.reveal(box.project.path + "/源码/main.swift")
            window.showFile(box.project.path + "/源码/main.swift")
            await window.viewer?.finishLoading()
            #expect(window.view == .files)
            try await render("files-wide", NSSize(width: 860, height: 420), ProjectFilesView(model: window))
            try await render("files-narrow", NSSize(width: 420, height: 420), ProjectFilesView(model: window))
            window.fileList.isOpen = true
            try await render("files-narrow-list", NSSize(width: 420, height: 420), ProjectFilesView(model: window))
            session.commit.set(try #require(session.status?.changes.first), selected: true)
            session.commit.message = "更新源码"
            window.show(.changes)
            window.show(try #require(session.status?.changes.first))
            await window.changes.finishLoading()
            #expect(window.view == .git)
            try await render("git-wide", NSSize(width: 860, height: 460), ProjectGitView(model: window))
            try await render("git-narrow", NSSize(width: 420, height: 460), ProjectGitView(model: window))
            window.gitList.isOpen = true
            try await render("git-narrow-list", NSSize(width: 420, height: 460), ProjectGitView(model: window))
            try await render("branches", NSSize(width: 380, height: 440), BranchMenu(model: window, dismiss: {}))
            let viewer = ChangeViewerModel(session: session)
            viewer.show(try #require(session.status?.changes.first))
            await viewer.finishLoading()
            try await render("diff", NSSize(width: 620, height: 320), ChangeView(model: viewer, actions: actions, openExternally: { _ in }))
            let topic = try #require(session.snapshot.refs(.local).first { $0.shortName == "topic" })
            actions.integrate(.merge, topic)
            await session.finishOperation()
            try await render("prompt", NSSize(width: 440, height: 340), OperationPromptView(prompt: try #require(box.prompts.last), dismiss: {}))
            try await box.confirm(session)
            viewer.show(try #require(session.status?.changes(in: .conflicted).first))
            await viewer.finishLoading()
            try await render("conflict", NSSize(width: 760, height: 460), ChangeView(model: viewer, actions: actions, openExternally: { _ in }))
            window.show(try #require(session.status?.changes(in: .conflicted).first))
            await window.changes.finishLoading()
            try await render("git-conflict", NSSize(width: 860, height: 520), ProjectGitView(model: window))
            window.close()
        }
    }
}
