import Foundation
@testable import GitKit
import Testing

@Suite struct Committing {
    private func change(_ status: GitStatus, _ area: GitFileChange.Area, _ path: String) throws -> GitFileChange {
        try #require(status.changes(in: area).first { $0.path == path }, "\(area) \(path)")
    }

    @Test func unselectedAndPartialStagingSurvives() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try repo.write("partial", "1\n2\n3\n4\n5\n6\n7\n8\n")
            try repo.write("staged", "a\n")
            try repo.write("work", "a\n")
            try repo.write("old name", "long enough content\nfor rename detection\n")
            let base = try await repo.commitAll("init")
            try repo.write("partial", "one\n2\n3\n4\n5\n6\n7\n8\n")
            try repo.write("staged", "b\n")
            try await repo.git("add", "partial", "staged")
            try repo.write("partial", "one\n2\n3\n4\n5\n6\n7\neight\n")
            try repo.write("work", "b\n")
            try repo.write("新 文件", "n\n")
            try await repo.git("mv", "old name", "new name")

            var status = try await repo.status()
            let selection = [try change(status, .unstaged, "work"), try change(status, .untracked, "新 文件"), try change(status, .staged, "new name")]
            let result = try await repo.commit(selection, message: "选中的\n\n# 不是注释\n", expectedHead: base)
            #expect(!result.indexIsStale)
            #expect(try await repo.files(of: result.commit, parent: base).map(\.path).sorted() == ["new name", "work", "新 文件"])
            #expect(try await repo.details(result.commit)?.message == "选中的\n\n# 不是注释")

            status = try await repo.status()
            #expect(status.partiallyStaged == ["partial"])
            #expect(status.changes.map(\.path).sorted() == ["partial", "partial", "staged"])
            #expect(try await repo.git("show", ":partial") == "one\n2\n3\n4\n5\n6\n7\n8")
            #expect(repo.read("partial") == "one\n2\n3\n4\n5\n6\n7\neight\n")
            #expect(try FileManager.default.contentsOfDirectory(atPath: repo.gitDirectory.path).allSatisfy { !$0.hasPrefix("workspace-index") })

            // 只选中已暂存的部分时，工作树中的后续改动不进入提交。
            let staged = try await repo.commit([try change(status, .staged, "partial")], message: "部分", expectedHead: result.commit)
            #expect(try await repo.git("show", "\(staged.commit):partial") == "one\n2\n3\n4\n5\n6\n7\n8")
            status = try await repo.status()
            #expect(status.changes(in: .unstaged).map(\.path) == ["partial"] && status.changes(in: .staged).map(\.path) == ["staged"])
        }
    }

    @Test func refusesAmbiguousOrOutdatedSelections() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try repo.write("a", "1\n")
            let base = try await repo.commitAll("init")
            try repo.write("a", "2\n")
            try await repo.git("add", "a")
            try repo.write("a", "3\n")
            let status = try await repo.status()
            await #expect(throws: GitWriteError.partialSelection(["a"])) {
                try await repo.commit(status.changes(in: .unstaged), message: "m", expectedHead: base)
            }
            try await repo.git("add", "a")
            await #expect(throws: GitWriteError.changed) { try await repo.commit(status.changes(in: .staged), message: "m", expectedHead: base) }
            await #expect(throws: GitWriteError.nothingSelected) { try await repo.commit([], message: "m", expectedHead: base) }
            #expect(try await repo.git("rev-parse", "HEAD") == base)
        }
    }

    @Test func firstCommitAndHooks() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try repo.write("a", "1\n")
            try repo.write("b", "1\n")
            try await repo.git("add", "b")
            var status = try await repo.status()
            let first = try await repo.commit(status.changes(in: .untracked), message: "第一个", expectedHead: nil)
            #expect(try await repo.files(of: first.commit, parent: nil).map(\.path) == ["a"])
            status = try await repo.status()
            #expect(status.changes.map(\.id) == [.init(area: .staged, path: "b")])

            // 钩子失败时提交与索引都保持原样。
            let hook = repo.gitDirectory.appendingPathComponent("hooks/pre-commit")
            func install(_ body: String) throws {
                try "#!/bin/sh\n\(body)\n".write(to: hook, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
            }
            try install("echo 检查未通过; exit 1")
            try repo.write("a", "2\n")
            status = try await repo.status()
            let failure = await #expect(throws: GitFailure.self) {
                try await repo.commit(status.changes(in: .unstaged), message: "m", expectedHead: first.commit)
            }
            #expect(failure?.details.contains("检查未通过") == true)
            #expect(try await repo.status() == status)

            // 钩子改写并重新暂存后，索引与提交一致。
            try install("echo formatted > a; git add a")
            let second = try await repo.commit(status.changes(in: .unstaged), message: "m", expectedHead: first.commit)
            #expect(try await repo.git("show", "\(second.commit):a") == "formatted")
            #expect(try await repo.status().changes.map(\.id) == [.init(area: .staged, path: "b")])
        }
    }

    @Test func stagingHandlesDeletionsAndLiteralNames() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try repo.write("*.txt", "1\n")
            try repo.write("a.txt", "1\n")
            try await repo.commitAll("init")
            try repo.write("*.txt", "2\n")
            try FileManager.default.removeItem(at: repo.worktree.appendingPathComponent("a.txt"))
            var status = try await repo.status()
            try await repo.stage([try change(status, .unstaged, "*.txt")])
            status = try await repo.status()
            #expect(status.changes(in: .staged).map(\.path) == ["*.txt"] && status.changes(in: .unstaged).map(\.path) == ["a.txt"])
            try await repo.stage(status.changes(in: .unstaged))
            try await repo.unstage([try change(await repo.status(), .staged, "*.txt")])
            status = try await repo.status()
            #expect(status.changes(in: .staged).map(\.path) == ["a.txt"] && status.changes(in: .unstaged).map(\.path) == ["*.txt"])
        }
    }
}

@Suite struct Syncing {
    /// 一个裸远端与两个克隆。
    private func clones(_ box: Sandbox) async throws -> (GitRepository, GitRepository) {
        let bare = box.root.appendingPathComponent("remote.git")
        try await box.client.run(["init", "-q", "--bare", bare.path], in: box.root, access: .write)
        let a = try await box.repository("a")
        try await a.git("remote", "add", "origin", bare.path)
        try a.write("f", "1\n")
        try await a.commitAll("init")
        let plan = try await a.pushPlan()
        #expect(plan.createsRemoteBranch && plan.setsUpstream && plan.destination == "origin/main" && plan.count == 1)
        try await a.push(plan)
        try await box.client.run(["clone", "-q", bare.path, "b"], in: box.root, access: .write)
        return (a, try await GitRepository.open(box.root.appendingPathComponent("b"), client: box.client, trusted: true)!)
    }

    @Test func pushPullAndDivergence() async throws {
        try await withSandbox { box in
            let (a, b) = try await clones(box)
            #expect(try await a.snapshot().currentRef?.upstream == "refs/remotes/origin/main")
            try b.write("g", "1\n")
            let pushed = try await b.commitAll("from b")
            let plan = try await b.pushPlan()
            #expect(!plan.setsUpstream && !plan.createsRemoteBranch && plan.commits.map(\.id) == [pushed])
            try await b.push(plan)
            #expect(try await a.pull() == .fastForwarded)
            #expect(try await a.pull() == .upToDate)
            #expect(try await a.git("rev-parse", "HEAD") == pushed)

            try b.write("g", "2\n")
            try await b.commitAll("b2")
            try await b.push(try await b.pushPlan())
            try a.write("f", "2\n")
            let local = try await a.commitAll("a2")
            try a.write("dirty", "x\n")
            // 远端已前进，推送被拒绝，本地保持不变。
            let failure = await #expect(throws: GitFailure.self) { try await a.push(try await a.pushPlan()) }
            #expect(failure?.reason == .rejected)
            #expect(try await a.pull() == .diverged(upstream: "refs/remotes/origin/main", ahead: 1, behind: 1))
            #expect(try await a.git("rev-parse", "HEAD") == local && a.read("dirty") == "x\n")
        }
    }

    @Test func pushTargetsNeverSurprise() async throws {
        try await withSandbox { box in
            let (a, _) = try await clones(box)
            // 以 origin/main 为上游的功能分支不会推送到 main。
            try await a.git("switch", "-q", "-c", "topic", "--track", "origin/main")
            try a.write("t", "1\n")
            try await a.commitAll("topic")
            let plan = try await a.pushPlan()
            #expect(plan.destination == "origin/topic" && plan.createsRemoteBranch && plan.count == 1)
            // 核对后又有新提交时要求重新核对。
            try await a.commitAll("later")
            await #expect(throws: GitWriteError.changed) { try await a.push(plan) }
            try await a.push(try await a.pushPlan())
            #expect(try await a.git("ls-remote", "--heads", "origin").contains("refs/heads/topic"))

            try await a.git("switch", "-q", "--detach")
            await #expect(throws: GitWriteError.detached) { try await a.pushPlan() }
            await #expect(throws: GitWriteError.detached) { try await a.pull() }
        }
    }

    @Test func branchesSwitchAndTrack() async throws {
        try await withSandbox { box in
            let (a, b) = try await clones(box)
            try await a.createBranch("功能/甲", at: nil, switching: true)
            try a.write("f", "topic\n")
            try await a.commitAll("topic")
            try await a.push(try await a.pushPlan())
            try await b.fetch()
            let remote = try #require(try await b.snapshot().refs(.remote).first { $0.shortName == "origin/功能/甲" })
            try await b.switchTo(remote)
            #expect(try await b.snapshot().currentRef?.upstream == remote.name)

            // 切换会覆盖未提交改动时，Git 拒绝且内容不变。
            try b.write("f", "local\n")
            let main = try #require(try await b.snapshot().refs(.local).first { $0.shortName == "main" })
            let failure = await #expect(throws: GitFailure.self) { try await b.switchTo(main) }
            #expect(failure?.reason == .wouldOverwrite && b.read("f") == "local\n")
            for name in ["-f", "a b", "", "@{-1}", "x..y"] {
                await #expect(throws: GitWriteError.invalidBranchName) { try await b.createBranch(name, at: nil, switching: false) }
            }
            try await b.createBranch("keep", at: main.name, switching: false)
            #expect(try await b.snapshot().branch == "功能/甲")
        }
    }

    @Test func missingRemoteAndUnreachableHostFail() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try await repo.commitAll("init")
            await #expect(throws: GitWriteError.noRemote) { try await repo.fetch() }
            await #expect(throws: GitWriteError.noUpstream) { try await repo.pull() }
            if ProcessInfo.processInfo.environment["GIT_ALLOW_PROTOCOL"] == "file" {
                // 隔离验证不连接 SSH，由本地 bare 仓库的传输程序模拟拒绝连接。
                let bare = box.root.appendingPathComponent("remote.git")
                try await repo.git("init", "-q", "--bare", bare.path)
                try await repo.git("remote", "add", "origin", bare.path)
                try await repo.git("config", "remote.origin.uploadpack", "echo 'Connection refused' >&2; exit 1; #")
            } else {
                try await repo.git("remote", "add", "origin", "ssh://nobody@127.0.0.1:1/x")
            }
            let failure = await #expect(throws: GitFailure.self) { try await repo.fetch() }
            #expect(failure?.reason == .network)
        }
    }

    @Test func writesAreSerialized() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try await repo.commitAll("init")
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<12 {
                    try repo.write("f\(index)", "x")
                    let change = GitFileChange(area: .untracked, kind: .added, path: "f\(index)")
                    group.addTask { try await repo.stage([change]) }
                }
                try await group.waitForAll()
            }
            #expect(try await repo.status().changes(in: .staged).count == 12)
        }
    }
}

@Suite struct Integrating {
    /// main 与 topic 对同一文件有两处连续冲突的提交。
    private func diverged(_ box: Sandbox) async throws -> GitRepository {
        let repo = try await box.repository()
        try repo.write("f", "base\n")
        try repo.write("other", "1\n")
        try await repo.commitAll("base")
        try await repo.git("switch", "-q", "-c", "topic")
        try repo.write("f", "topic 1\n")
        try await repo.commitAll("topic 1")
        try repo.write("f", "topic 2\n")
        try await repo.commitAll("topic 2")
        try await repo.git("switch", "-q", "main")
        try repo.write("f", "main\n")
        try await repo.commitAll("main 1")
        return repo
    }

    private func plan(_ repo: GitRepository, _ kind: GitIntegrationPlan.Kind, _ branch: String) async throws -> GitIntegrationPlan {
        let ref = try #require(try await repo.snapshot().refs(.local).first { $0.shortName == branch })
        return try await repo.integrationPlan(kind, target: ref)
    }

    @Test func fastForwardAndCleanMerge() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            let base = try await repo.commitAll("base")
            try await repo.git("switch", "-q", "-c", "topic")
            try repo.write("t", "1\n")
            let topic = try await repo.commitAll("topic")
            try await repo.git("switch", "-q", "main")
            var plan = try await plan(repo, .merge, "topic")
            #expect(plan.count == 1 && plan.behind == 1 && !plan.isUpToDate)
            #expect(try await repo.perform(plan) == .completed)
            #expect(try await repo.git("rev-parse", "HEAD") == topic)
            plan = try await self.plan(repo, .merge, "topic")
            #expect(plan.isUpToDate)

            try await repo.git("switch", "-q", "-c", "side", base)
            try repo.write("s", "1\n")
            let side = try await repo.commitAll("side")
            #expect(try await repo.perform(try await self.plan(repo, .merge, "main")) == .completed)
            #expect(try await repo.git("log", "-1", "--format=%P|%s") == "\(side) \(topic)|Merge branch 'main' into side")
            #expect(repo.read("t") == "1\n" && repo.read("s") == "1\n")
        }
    }

    @Test func mergeConflictCanBeResolvedOrAborted() async throws {
        try await withSandbox { box in
            let repo = try await diverged(box)
            let main = try await repo.git("rev-parse", "main"), topic = try await repo.git("rev-parse", "topic")
            // 与合并无关的未提交改动在中止后仍然保留。
            try repo.write("other", "dirty\n")
            let plan = try await plan(repo, .merge, "topic")
            #expect(plan.dirtyFiles == 1 && plan.count == 2)
            #expect(try await repo.perform(plan) == .stopped)
            var operation = try #require(try await repo.snapshot().operation)
            #expect(operation.kind == .merge && operation.target == topic)
            await #expect(throws: GitWriteError.unresolved(["f"])) { try await repo.continueOperation(operation) }
            let change = try #require(try await repo.status().changes(in: .conflicted).first)
            let contents = try await repo.conflict(change)
            #expect(contents.ours?.text == "main\n" && contents.theirs?.text == "topic 2\n" && contents.result?.text.contains("=======") == true)
            #expect(repo.containsConflictMarkers(change))
            try await repo.abortOperation(operation)
            #expect(try await repo.git("rev-parse", "HEAD") == main && repo.read("other") == "dirty\n" && repo.read("f") == "main\n")
            #expect(try await repo.snapshot().operation == nil)
            await #expect(throws: GitWriteError.changed) { try await repo.abortOperation(operation) }

            #expect(try await repo.perform(try await self.plan(repo, .merge, "topic")) == .stopped)
            // 重新打开仓库，等同于应用重启。
            let reopened = try #require(try await GitRepository.open(repo.worktree, client: box.client, trusted: true))
            operation = try #require(try await reopened.snapshot().operation)
            try await reopened.resolve(change, using: .theirs)
            #expect(reopened.read("f") == "topic 2\n")
            try await reopened.restoreConflict(change)
            #expect(try await reopened.status().changes(in: .conflicted).count == 1 && reopened.containsConflictMarkers(change))
            try reopened.write("f", "merged\n")
            try await reopened.markResolved(change)
            #expect(try await reopened.continueOperation(operation) == .completed)
            #expect(try await repo.git("log", "-1", "--format=%P|%s") == "\(main) \(topic)|Merge branch 'topic'")
            #expect(try await repo.git("show", "HEAD:f") == "merged" && repo.read("other") == "dirty\n")
        }
    }

    @Test func rebaseStopsAtEachConflict() async throws {
        try await withSandbox { box in
            let repo = try await diverged(box)
            try await repo.git("switch", "-q", "topic")
            let topic = try await repo.git("rev-parse", "topic"), main = try await repo.git("rev-parse", "main")
            let plan = try await plan(repo, .rebase, "main")
            #expect(plan.count == 2 && plan.behind == 1 && plan.published == 0 && plan.merges == 0)
            #expect(try await repo.perform(plan) == .stopped)
            var operation = try #require(try await repo.snapshot().operation)
            #expect(operation == GitOperation(kind: .rebase, branch: "topic", target: main, step: 1, total: 2))
            try await repo.abortOperation(operation)
            #expect(try await repo.git("rev-parse", "HEAD") == topic)
            #expect(try await repo.snapshot().branch == "topic")

            #expect(try await repo.perform(try await self.plan(repo, .rebase, "main")) == .stopped)
            operation = try #require(try await repo.snapshot().operation)
            var change = try #require(try await repo.status().changes(in: .conflicted).first)
            // 变基时“ours”是目标分支，“theirs”是正在重放的提交。
            #expect(try await repo.conflict(change).ours?.text == "main\n")
            try repo.write("f", "topic 1 on main\n")
            try await repo.markResolved(change)
            #expect(try await repo.continueOperation(operation) == .stopped)
            operation = try #require(try await repo.snapshot().operation)
            #expect(operation.step == 2)
            change = try #require(try await repo.status().changes(in: .conflicted).first)
            try await repo.resolve(change, using: .theirs)
            #expect(try await repo.continueOperation(operation) == .completed)
            #expect(try await repo.git("rev-parse", "HEAD~2") == main && repo.read("f") == "topic 2\n")
            #expect(try await repo.snapshot().branch == "topic")
        }
    }

    @Test func skippingAnEmptiedCommit() async throws {
        try await withSandbox { box in
            let repo = try await diverged(box)
            try await repo.git("switch", "-q", "topic")
            _ = try await repo.perform(try await plan(repo, .rebase, "main"))
            #expect(try await repo.skipCommit(try #require(try await repo.snapshot().operation)) == .stopped)
            #expect(try await repo.skipCommit(try #require(try await repo.snapshot().operation)) == .completed)
            #expect(try await repo.git("rev-parse", "HEAD") == repo.git("rev-parse", "main"))
        }
    }

    @Test func deletedSideAndDirtyRebase() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try repo.write("f", "1\n")
            try await repo.commitAll("base")
            try await repo.git("switch", "-q", "-c", "topic")
            try await repo.git("rm", "-q", "f")
            try await repo.commitAll("delete")
            try await repo.git("switch", "-q", "main")
            try repo.write("f", "2\n")
            try await repo.commitAll("edit")
            #expect(try await repo.perform(try await plan(repo, .merge, "topic")) == .stopped)
            let change = try #require(try await repo.status().changes(in: .conflicted).first)
            let contents = try await repo.conflict(change)
            #expect(change.conflictCode == "UD" && contents.theirs == nil && contents.ours?.text == "2\n")
            try await repo.resolve(change, using: .theirs)
            #expect(repo.read("f") == nil)
            #expect(try await repo.continueOperation(try #require(try await repo.snapshot().operation)) == .completed)

            try repo.write("g", "1\n")
            try await repo.commitAll("g")
            try await repo.git("switch", "-q", "topic")
            try repo.write("h", "1\n")
            try await repo.commitAll("h")
            try repo.write("h", "dirty\n")
            let failure = await #expect(throws: GitFailure.self) { try await repo.perform(try await self.plan(repo, .rebase, "main")) }
            #expect(failure?.reason == .dirty && repo.read("h") == "dirty\n")
        }
    }

    @Test func publishedCommitsAreCounted() async throws {
        try await withSandbox { box in
            let repo = try await diverged(box)
            let bare = box.root.appendingPathComponent("r.git")
            try await box.client.run(["init", "-q", "--bare", bare.path], in: box.root, access: .write)
            try await repo.git("remote", "add", "origin", bare.path)
            try await repo.git("switch", "-q", "topic")
            try await repo.git("push", "-q", "origin", "topic")
            try await repo.commitAll("local only")
            let plan = try await plan(repo, .rebase, "main")
            #expect(plan.count == 3 && plan.published == 2)
        }
    }
}
