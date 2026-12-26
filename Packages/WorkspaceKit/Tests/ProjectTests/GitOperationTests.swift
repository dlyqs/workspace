import AppKit
import GitKit
@testable import ProjectKit
import SwiftUI
import Testing

@MainActor private extension Fixture {
    func readGit(_ arguments: String...) async throws -> String {
        try await client.run(arguments, in: project, access: .read).line
    }

    func nextPrompt(_ session: ProjectSession) async throws -> OperationPrompt {
        await session.finishOperation()
        let pending = prompts.popLast()
        return try #require(pending, "\(session.notice?.title ?? "没有确认框") \(session.notice?.details ?? "")")
    }

    func partial() async throws -> ProjectSession {
        try await git("init", "-q")
        try write("Sources/Route.swift", "struct Route {\n    let retries = 1\n    let timeout = 30\n}\n")
        try write("Tests/RouteTests.swift", "let expected = 1\n")
        try await commit("初始版本")
        try write("Sources/Route.swift", "struct Route {\n    let retries = 3\n    let timeout = 30\n}\n")
        try write("Tests/RouteTests.swift", "let expected = 3\n")
        try await git("add", "-A")
        try write("Sources/Route.swift", "struct Route {\n    let retries = 3\n    let timeout = 60\n}\n")
        try write("Notes.md", "待确认超时时间\n")
        let session = try await session()
        session.commit.message = "更新路线重试次数和对应测试"
        return session
    }
}

@Suite @MainActor struct GitOperationTests {
    @Test func partialReviewAndLayout() async throws {
        try await withFixture { box in
            let session = try await box.partial()
            let panel = box.window(session)
            defer { panel.close() }
            let working = try #require(session.status?.changes(in: .unstaged).first)
            panel.reviewChanges()
            panel.show(working)
            await panel.changes.finishLoading()
            let old = session.snapshot.head
            let index = try await box.readGit("ls-files", "-s")
            panel.actions.commit()
            let prompt = try await box.nextPrompt(session)
            let review = try #require(prompt.review)
            await review.finishLoading()
            #expect(review.preview.included.map(\.path) == ["Sources/Route.swift", "Tests/RouteTests.swift"])
            #expect(review.preview.remaining.map(\.path) == ["Sources/Route.swift", "Notes.md"])
            #expect(review.state.content?.text.contains("retries = 3") == true)
            #expect(review.state.content?.text.contains("timeout = 60") == false)
            #expect(review.current.area == .staged && review.push == nil)
            try await render(prompt, width: 900, height: 540, name: "wide")
            review.show(working)
            await review.finishLoading()
            #expect(review.state.content?.text.contains("timeout = 60") == true)
            #expect(review.current == working && review.versions(working) == "暂存区 → 工作区")
            try await render(prompt, width: 420, height: 540, name: "narrow")
            review.stop()
            #expect(try await box.readGit("ls-files", "-s") == index)
            #expect(session.snapshot.head == old && session.commit.selection.count == 2 && !session.commit.message.isEmpty)
            #expect(panel.selectedChange == working.id && panel.changes.change == working)
            panel.actions.commit()
            try await box.confirm(session)
            #expect(session.notice?.level == .success && session.snapshot.head != old)
            #expect(try await box.readGit("show", "HEAD:Sources/Route.swift").contains("timeout = 30"))
            #expect(try await box.readGit("show", ":Tests/RouteTests.swift") == "let expected = 3")
            #expect(session.status?.changes(in: .staged).isEmpty == true)
            #expect(session.status?.changes(in: .unstaged).map(\.path) == [working.path])
            #expect(try String(contentsOf: box.project.appendingPathComponent(working.path), encoding: .utf8).contains("timeout = 60"))
        }
    }

    @Test func sharedSelectionsAndOutsideEditsInvalidateReview() async throws {
        try await withFixture { box in
            let session = try await box.partial()
            let first = box.window(session), other = box.window(session)
            defer { first.close(); other.close() }
            let head = session.snapshot.head
            let working = try #require(session.status?.changes(in: .unstaged).first)
            first.actions.commit()
            let pending = try await box.nextPrompt(session)
            other.session.commit.set(working, selected: true)
            #expect(first.session.commit.combinedPaths == [working.path] && pending.review?.changed == true)
            pending.perform(pending)
            await session.finishOperation()
            #expect(session.notice?.level == .attention && session.snapshot.head == head)
            first.actions.commit()
            let second = try await box.nextPrompt(session)
            let combined = try #require(second.review)
            await combined.finishLoading()
            #expect(combined.preview.included.count == 2 && combined.preview.remaining.count == 1)
            #expect(combined.state.content?.text.contains("timeout = 60") == true)
            #expect(combined.state.content?.text.contains("retries = 1") == true)
            other.session.commit.message = "另一窗口更新"
            second.perform(second)
            await session.finishOperation()
            #expect(first.session.commit.message == "另一窗口更新" && session.snapshot.head == head)

            first.actions.commit()
            let third = try await box.nextPrompt(session)
            try box.write(working.path, "不同的外部版本\n")
            third.perform(third)
            await session.finishOperation()
            #expect(session.notice?.level == .attention && session.snapshot.head == head)
            #expect(try await box.readGit("show", ":Sources/Route.swift").contains("retries = 3"))
            first.actions.commit()
            let fourth = try await box.nextPrompt(session)
            try await box.git("add", "Notes.md")
            fourth.perform(fourth)
            await session.finishOperation()
            #expect(session.notice?.level == .attention && session.snapshot.head == head)
            #expect(try await box.readGit("show", ":Notes.md") == "待确认超时时间")
            #expect(session.commit.message == "另一窗口更新")
        }
    }

    @Test func checksBranchIdentityAndTargetBeforeWriting() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try await box.commit("base")
            let session = try await box.session(), actions = box.actions(session)
            actions.createBranch(from: nil)
            try await box.confirm(session) { $0.text = "feature/routes"; $0.isOptionOn = false }
            #expect(session.snapshot.branch == "main")
            let ref = try #require(session.snapshot.refs(.local).first { $0.shortName == "feature/routes" })
            actions.switchTo(ref)
            try await box.confirm(session)
            #expect(session.snapshot.branch == "feature/routes")
            try await box.commit("new")
            await session.reload(.all)
            let main = try #require(session.snapshot.refs(.local).first { $0.shortName == "main" })
            actions.switchTo(main)
            let stale = try await box.nextPrompt(session)
            try await box.git("branch", "-f", "main", "HEAD")
            stale.perform(stale)
            await session.finishOperation()
            #expect(session.snapshot.branch == "feature/routes" && session.notice?.level == .attention)
            actions.createBranch(from: nil)
            let create = try await box.nextPrompt(session)
            create.text = "stale"
            try await box.git("switch", "-q", "main")
            create.perform(create)
            await session.finishOperation()
            #expect(session.snapshot.branch == "main" && session.notice?.level == .attention)
            #expect(!session.snapshot.refs.contains { $0.shortName == "stale" })
        }
    }

    @Test func fetchedAndPulledVersionsAreDistinct() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try await box.commit("base")
            let bare = box.root.appendingPathComponent("origin.git")
            try await box.git("init", "-q", "--bare", bare.path)
            try await box.git("remote", "add", "origin", bare.path)
            try await box.git("push", "-q", "-u", "origin", "main")
            let base = try await box.readGit("rev-parse", "HEAD")
            try await box.git("switch", "-q", "-c", "producer")
            try box.write("file", "remote\n")
            try await box.commit("remote")
            try await box.git("push", "-q", "origin", "producer:main")
            let remote = try await box.readGit("rev-parse", "HEAD")
            try await box.git("switch", "-q", "main")
            try await box.git("update-ref", "refs/remotes/origin/main", base)
            let session = try await box.session(), actions = box.actions(session)
            #expect(GitText.syncStatus(session).contains("远程实时状态未知"))
            actions.fetch()
            try await box.confirm(session)
            #expect(session.snapshot.head == base && session.snapshot.currentRef?.behind == 1)
            #expect(session.fetchedAt != nil && GitText.syncStatus(session).contains("落后 1"))
            actions.pull()
            try await box.confirm(session)
            #expect(session.snapshot.head == remote && session.snapshot.currentRef?.behind == 0)
            #expect(try await box.readGit("show", ":file") == "remote")
            #expect(try String(contentsOf: box.project.appendingPathComponent("file"), encoding: .utf8) == "remote\n")
        }
    }

    @Test func rebaseRecoveryUsesActualSides() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a", "base\n")
            try await box.commit("base")
            try await box.git("switch", "-q", "-c", "topic")
            try box.write("a", "topic\n")
            try await box.commit("topic")
            try await box.git("switch", "-q", "main")
            try box.write("a", "main\n")
            try await box.commit("main")
            let session = try await box.session(), actions = box.actions(session)
            let head = try #require(session.snapshot.head)
            let topic = try #require(session.snapshot.refs(.local).first { $0.shortName == "topic" })
            actions.integrate(.rebase, topic)
            try await box.confirm(session)
            let change = try #require(session.status?.changes(in: .conflicted).first)
            #expect(GitText.sides(session.snapshot).ours.contains(topic.commit.prefix(8)))
            #expect(GitText.sides(session.snapshot).theirs.contains(head.prefix(8)))
            actions.resolve(change, using: .ours)
            let stale = try await box.nextPrompt(session)
            try box.write("a", "手工处理\n")
            stale.perform(stale)
            await session.finishOperation()
            #expect(session.conflicts == 1 && session.notice?.level == .attention)
            #expect(try String(contentsOf: box.project.appendingPathComponent("a"), encoding: .utf8) == "手工处理\n")
            actions.restoreConflict(change)
            try await box.confirm(session)
            #expect(session.repository?.containsConflictMarkers(change) == true)
            actions.abortOperation()
            try await box.confirm(session) { #expect($0.isDestructive) }
            #expect(session.snapshot.head == head && session.snapshot.operation == nil)
            actions.integrate(.rebase, topic)
            try await box.confirm(session)
            try box.write("a", "merged\n")
            actions.markResolved(change)
            try await box.confirm(session)
            #expect(session.conflicts == 0 && session.snapshot.operation != nil)
            #expect(try await box.readGit("show", ":a") == "merged")
            actions.continueOperation()
            try await box.confirm(session)
            #expect(session.snapshot.operation == nil && session.snapshot.branch == "main")
            #expect(try await box.readGit("rev-parse", "HEAD~1") == topic.commit)
            #expect(try await box.readGit("show", "HEAD:a") == "merged")
        }
    }

    @Test func hookChangesStayLocalForReview() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("file", "original\n")
            try await box.commit("original")
            let bare = box.root.appendingPathComponent("remote.git")
            try await box.git("init", "-q", "--bare", bare.path)
            try await box.git("remote", "add", "origin", bare.path)
            try await box.git("push", "-q", "-u", "origin", "main")
            let old = try await box.readGit("rev-parse", "main")
            try box.write("file", "reviewed\n")
            try await box.git("add", "file")
            let hook = box.project.appendingPathComponent(".git/hooks/pre-commit")
            try "#!/bin/sh\necho formatted > file\ngit add file\n".write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
            let session = try await box.session(), actions = box.actions(session)
            session.commit.message = "pre-commit"
            actions.commitAndPush()
            let prompt = try await box.nextPrompt(session)
            let review = try #require(prompt.review)
            await review.finishLoading()
            #expect(review.state.content?.text.contains("reviewed") == true && review.push?.destination == "origin/main")
            try await render(prompt, width: 420, height: 500, name: "push")
            prompt.perform(prompt)
            await session.finishOperation()
            #expect(session.notice?.level == .attention && session.notice?.title.contains("尚未推送") == true)
            #expect(session.snapshot.head != old && session.snapshot.currentRef?.ahead == 1)
            #expect(try await box.readGit("show", "HEAD:file") == "formatted")
            #expect(try await box.client.run(["rev-parse", "main"], in: bare, access: .read).line == old)
        }
    }

    @Test func partialIndexActionsRequireUnchangedInput() async throws {
        try await withFixture { box in
            let session = try await box.partial(), actions = box.actions(session)
            let change = try #require(session.status?.changes(in: .unstaged).first)
            let original = try await box.readGit("ls-files", "-s")
            actions.stage([change])
            let stale = try await box.nextPrompt(session)
            #expect(stale.isDestructive)
            try box.write(change.path, "updated\n")
            stale.perform(stale)
            await session.finishOperation()
            #expect(session.notice?.level == .attention)
            #expect(try await box.readGit("ls-files", "-s") == original)
            actions.stage([change])
            try await box.confirm(session)
            #expect(try await box.readGit("show", ":\(change.path)") == "updated")
            try box.write(change.path, "work\n")
            await session.reload(.all)
            let staged = try #require(session.status?.changes(in: .staged).first { $0.path == change.path })
            actions.unstage([staged])
            try await box.confirm(session) { #expect($0.isDestructive) }
            #expect(try await box.readGit("show", ":\(change.path)").contains("retries = 1"))
            #expect(try String(contentsOf: box.project.appendingPathComponent(change.path), encoding: .utf8) == "work\n")
        }
    }

    private func render(_ prompt: OperationPrompt, width: CGFloat, height: CGFloat, name: String) async throws {
        let size = CGSize(width: width, height: height)
        let view = NSHostingView(rootView: OperationPromptView(prompt: prompt, available: size, dismiss: {})
            .background(Color(nsColor: .windowBackgroundColor)))
        let holder = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        holder.appearance = NSAppearance(named: .aqua)
        holder.contentView = view
        defer { holder.contentView = nil }
        try await Task.sleep(for: .milliseconds(150))
        view.layoutSubtreeIfNeeded()
        #expect(!holder.isVisible && view.frame.size == size)
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        if let folder = ProcessInfo.processInfo.environment["WORKSPACE_OPERATION_IMAGES"] {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
            try image.representation(using: .png, properties: [:])?.write(to: url)
        }
    }
}
