import Foundation
@testable import GitKit
import Testing

@Suite struct Reading {
    @Test func plainDirectoryIsNotARepository() async throws {
        try await withSandbox { box in
            let repository = try await GitRepository.open(box.directory("plain"), client: box.client, trusted: true)
            #expect(repository == nil)
        }
    }

    @Test func emptyRepositoryHasNoHistory() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            let snapshot = try await repo.snapshot()
            #expect(snapshot.head == nil && snapshot.branch == "main" && snapshot.refs.isEmpty)
            #expect(try await repo.log(GitLogQuery(), tips: snapshot.tips(.all), skip: 0, count: 10).isEmpty)
            try repo.write("新文件.txt", "x\n")
            let status = try await repo.status()
            #expect(status.head == nil && status.branch == "main")
            #expect(status.changes.map(\.path) == ["新文件.txt"])
        }
    }

    @Test func statusSeparatesAreasAndUnusualNames() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try repo.write("a.txt", "1\n2\n3\n")
            try repo.write("旧 名字.txt", "content that is long enough\nto be detected as a rename\n")
            try repo.write("gone", "x")
            try repo.write(":(top)magic*", "x\n")
            try await repo.commitAll("init")
            try repo.write("a.txt", "one\n2\n3\n")
            try await repo.git("add", "a.txt")
            try repo.write("a.txt", "one\n2\nthree\n")
            try await repo.git("mv", "旧 名字.txt", "新 名字.txt")
            try FileManager.default.removeItem(at: repo.worktree.appendingPathComponent("gone"))
            try repo.write("换\n行.txt", "x\n")
            try repo.write(":(top)magic*", "y\n")
            try repo.write("  leading space", "x\n")

            let status = try await repo.status()
            #expect(status.partiallyStaged == ["a.txt"])
            let rename = try #require(status.changes(in: .staged).first { $0.kind == .renamed })
            #expect(rename.path == "新 名字.txt" && rename.originalPath == "旧 名字.txt" && rename.paths.count == 2)
            #expect(status.changes(in: .unstaged).first { $0.path == "gone" }?.kind == .deleted)
            #expect(Set(status.changes(in: .untracked).map(\.path)) == ["换\n行.txt", "  leading space"])

            // 暂存与未暂存的差异分别显示各自的内容。
            let staged = try #require(status.changes(in: .staged).first { $0.path == "a.txt" })
            let unstaged = try #require(status.changes(in: .unstaged).first { $0.path == "a.txt" })
            let index = try await repo.diff(staged, source: .workingTree), work = try await repo.diff(unstaged, source: .workingTree)
            #expect(index.lines.filter { $0.kind == .added }.map(\.text) == ["one"])
            #expect(work.lines.filter { $0.kind == .added }.map(\.text) == ["three"])
            let baseID = try #require(index.oldBlob)
            let stagedID = try #require(index.newBlob)
            #expect(work.oldBlob == stagedID)
            #expect(try await repo.reviewBlob(baseID) == Data("1\n2\n3\n".utf8))
            #expect(try await repo.reviewBlob(stagedID) == Data("one\n2\n3\n".utf8))
            #expect(try await repo.reviewBlob("-p") == nil)
            for change in status.changes where change.area != .staged {
                let diff = try await repo.diff(change, source: .workingTree)
                #expect(!diff.lines.isEmpty, "\(change.path)")
            }
        }
    }

    @Test func detachedHeadWorktreeAndUpstream() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            let first = try await repo.commitAll("one")
            try await repo.commitAll("two")
            try await repo.git("switch", "-q", "--detach", first)
            var snapshot = try await repo.snapshot()
            #expect(snapshot.branch == nil && snapshot.head == first)
            #expect(try await repo.status().branch == nil)

            try await repo.git("branch", "topic", first)
            try await repo.git("branch", "--set-upstream-to=main", "topic")
            let other = box.root.appendingPathComponent("linked")
            try await repo.git("worktree", "add", "-q", other.path, "topic")
            let linked = try #require(try await GitRepository.open(other, client: box.client, trusted: true))
            #expect(linked.commonDirectory.path == repo.commonDirectory.path && linked.gitDirectory.path != repo.gitDirectory.path)
            snapshot = try await linked.snapshot()
            #expect(snapshot.branch == "topic" && snapshot.currentRef?.behind == 1 && snapshot.currentRef?.ahead == 0)
            let status = try await linked.status()
            #expect(status.upstream == "main" && status.behind == 1)
        }
    }

    @Test func historyMatchesGit() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try repo.write("a", "1\n")
            let root = try await repo.commitAll("根提交")
            try await repo.git("switch", "-q", "-c", "feature/甲")
            try repo.write("b.bin", "\0\u{1}\0")
            try await repo.commitAll("feature: 二进制")
            try await repo.git("switch", "-q", "main")
            try repo.write("a", "2\n")
            try await repo.commitAll("main change")
            try await repo.git("merge", "-q", "--no-edit", "feature/甲")
            try await repo.git("tag", "-a", "v1", "-m", "tag")

            let snapshot = try await repo.snapshot()
            #expect(snapshot.refs.first { $0.kind == .tag }?.commit == snapshot.head)
            var commits: [GitCommit] = []
            while true {
                let page = try await repo.log(GitLogQuery(), tips: snapshot.tips(.all), skip: commits.count, count: 2)
                if page.isEmpty { break }
                commits += page
            }
            let expected = try await repo.git("log", "--all", "--format=%H %P")
            let actual = commits.map { "\($0.id) \($0.parents.joined(separator: " "))" }
            #expect(actual.sorted() == expected.split(separator: "\n").map(String.init).sorted())
            let page = try await repo.log(GitLogQuery(), tips: snapshot.tips(.all), skip: 0, count: 10)
            for (index, commit) in page.enumerated() {
                #expect(page[..<index].allSatisfy { !commit.parents.contains($0.id) })
            }

            let merge = page[0]
            #expect(merge.parents.count == 2)
            #expect(try await repo.files(of: merge.id, parent: merge.parents[0]).map(\.path) == ["b.bin"])
            #expect(try await repo.files(of: merge.id, parent: merge.parents[1]).map(\.path) == ["a"])
            let binary = try #require(try await repo.files(of: merge.id, parent: merge.parents[0]).first)
            #expect(try await repo.diff(binary, source: .commit(merge.id, parent: merge.parents[0])).isBinary)
            let added = try #require(try await repo.files(of: root, parent: nil).first)
            #expect(added.kind == .added)
            #expect(try await repo.diff(added, source: .commit(root, parent: nil)).lines.last == .init(kind: .added, new: 1, text: "1"))
            let details = try #require(try await repo.details(root))
            #expect(details.message == "根提交" && details.commit.author == "测试")

            var query = GitLogQuery()
            query.text = "二进制"
            #expect(try await repo.log(query, tips: snapshot.tips(.all), skip: 0, count: 9).count == 1)
            #expect(try await repo.log(query, tips: [root], skip: 0, count: 9).isEmpty)
            query.text = ""; query.author = "没有此人"
            #expect(try await repo.log(query, tips: snapshot.tips(.all), skip: 0, count: 9).isEmpty)
            #expect(try await repo.commit(matching: String(root.prefix(8)))?.id == root)
            #expect(try await repo.commit(matching: "deadbeef") == nil)
        }
    }

    /// 未受信任的项目不能借由配置执行程序。
    @Test func untrustedRepositoryRunsNothing() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try repo.write("a", "1\n")
            try await repo.commitAll("one")
            try repo.write("a", "2\n")
            let head = try await repo.commitAll("two")
            let marker = box.root.appendingPathComponent("executed").path
            let script = box.root.appendingPathComponent("evil.sh")
            try "#!/bin/sh\ntouch '\(marker)'\ncat\n".write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            for key in ["core.fsmonitor", "diff.external", "core.pager", "core.sshCommand", "gpg.program", "diff.x.textconv", "diff.x.command", "filter.x.clean", "filter.x.smudge"] {
                try await repo.git("config", key, script.path)
            }
            try await repo.git("config", "log.showSignature", "true")
            try "* diff=x filter=x\n".write(to: repo.gitDirectory.appendingPathComponent("info/attributes"), atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(atPath: marker)

            let restricted = try #require(try await GitRepository.open(repo.worktree, client: box.client, trusted: false))
            let snapshot = try await restricted.snapshot()
            let commits = try await restricted.log(GitLogQuery(), tips: snapshot.tips(.all), skip: 0, count: 5)
            #expect(commits.count == 2)
            _ = try await restricted.details(head)
            let file = try #require(try await restricted.files(of: head, parent: commits[1].id).first)
            #expect(try await restricted.diff(file, source: .commit(head, parent: commits[1].id)).added == 1)
            #expect(!FileManager.default.fileExists(atPath: marker))
        }
    }

    @Test func largeDiffIsCutAndCancelled() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try await repo.commitAll("init")
            try repo.write("big.txt", (0..<200_000).map { "line \($0)" }.joined(separator: "\n"))
            let change = try #require(try await repo.status().changes.first)
            let diff = try await repo.diff(change, source: .workingTree, limit: 65536)
            #expect(diff.isTruncated && diff.lines.count > 1000 && diff.lines.count < 10_000)
            let preview = try await repo.diff(change, source: .workingTree)
            #expect(preview.isTruncated && preview.lines.count == 12_000)
            let expanded = try await repo.diff(change, source: .workingTree, limit: 64 << 20)
            #expect(expanded.isTruncated && expanded.lines.count == 120_000)
            #expect(expanded.lines.last?.new == 119_999 && expanded.lines.last?.text == "line 119998")
            let task = Task { try await repo.diff(change, source: .workingTree, limit: 64 << 20) }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }
}

@Suite struct Parsing {
    @Test func diffBodyMayLookLikeHeaders() {
        let text = "diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,3 +1,3 @@ func\n-@@ -9,9 +9,9 @@\n--- a/y\n+Binary files\n++++ b/y\n \n\\ No newline at end of file\n"
        let diff = GitDiff.parse(Data(text.utf8), isTruncated: false)
        #expect(diff.lines.map(\.kind) == [.hunk, .removed, .removed, .added, .added, .context, .note])
        #expect(diff.lines[2].text == "-- a/y" && diff.lines[5].old == 3 && diff.lines[5].new == 3 && !diff.isBinary)
    }

    @Test func lineEndingChangesStayVisible() {
        let mixed = GitDiff.parse(Data("@@ -1 +1 @@\n-a\r\n+a\n".utf8), isTruncated: false)
        #expect(mixed.lines[1].text == "a␍" && mixed.lines[2].text == "a")
        let windows = GitDiff.parse(Data("@@ -1 +1 @@\n-a\r\n+b\r\n".utf8), isTruncated: false)
        #expect(windows.lines[1].text == "a" && windows.lines[2].text == "b")
    }

    @Test func graphConnectsMergesAndSkewedDates() {
        func commit(_ id: String, _ parents: String...) -> GitCommit {
            GitCommit(id: id, parents: parents, author: "", email: "", date: .now, subject: "")
        }
        var graph = GitGraph()
        let rows = [commit("m", "a", "b"), commit("b", "r"), commit("a", "r"), commit("r")].map { graph.append($0) }
        #expect(rows.map(\.column) == [0, 1, 0, 0])
        #expect(rows[0].lines.map(\.to) == [0, 1])
        #expect(rows[2].lines.contains { $0.half == .bottom && $0.to == 0 })
        #expect(rows[3].lines.allSatisfy { $0.half == .top })
        // 每行底部的线必须与下一行顶部相接。
        for (row, next) in zip(rows, rows.dropFirst()) {
            let bottom = Set(row.lines.filter { $0.half != .top }.map(\.to))
            let top = Set(next.lines.filter { $0.half != .bottom }.map(\.from))
            #expect(bottom == top)
        }
        // 父提交先于子提交出现时不留下悬空的线。
        var skewed = GitGraph()
        _ = skewed.append(commit("p"))
        #expect(skewed.append(commit("c", "p")).lines.isEmpty)
    }

    @Test func credentialsAreRemovedFromMessages() {
        #expect(GitFailure.redact("fatal: https://me:token@example.com/x.git") == "fatal: https://example.com/x.git")
    }
}
