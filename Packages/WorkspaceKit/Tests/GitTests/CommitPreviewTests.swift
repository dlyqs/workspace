import Foundation
@testable import GitKit
import Testing

@Suite struct CommitPreviews {
    @Test func cancelLeavesEveryRepositoryFileIntact() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try repo.write("a", "base\n")
            try repo.write("b", "base\n")
            let base = try await repo.commitAll("base")
            try repo.write("a", "index\n")
            try repo.write("b", "kept\n")
            try await repo.git("add", "a", "b")
            try repo.write("a", "working\n")
            try repo.write("new: *.txt", "new\n")
            func contents() throws -> [String: Data] {
                let files = FileManager.default
                var result: [String: Data] = [:]
                for path in try files.subpathsOfDirectory(atPath: repo.worktree.path) {
                    let url = repo.worktree.appendingPathComponent(path)
                    if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                        result[path] = try Data(contentsOf: url)
                    }
                }
                return result
            }
            let before = try contents()
            let status = try await repo.status(), checked = try await repo.checking(repo.snapshot(), status: status)
            let selection = status.changes.filter { $0.path != "b" }
            do {
                let preview = try await checked.previewCommit(selection)
                #expect(preview.included.map(\.path) == ["a", "new: *.txt"])
                #expect(preview.remaining.map(\.path) == ["b"])
                let diff = try await preview.diff(preview.included[0])
                #expect(diff.lines.filter { $0.kind == .removed }.map(\.text) == ["base"])
                #expect(diff.lines.filter { $0.kind == .added }.map(\.text) == ["working"])
                #expect(try await preview.diff(preview.included[1]).added == 1)
            }
            #expect(try contents() == before)
            let preview = try await checked.previewCommit(selection)
            let result = try await checked.commit(selection, message: "checked", expectedHead: base, preview: preview)
            #expect(!result.indexIsStale)
            #expect(try await repo.git("show", "HEAD:a") == "working")
            #expect(try await repo.git("show", "HEAD:b") == "base")
            #expect(try await repo.git("show", ":b") == "kept")
            #expect(try await repo.git("show", "HEAD:new: *.txt") == "new")
            #expect(try await repo.status().changes.map(\.path) == ["b"])
        }
    }

    @Test func initialCommitAndRenameKeepExactScope() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try repo.write("source", "first\nsecond\nthird\n")
            try repo.write("other", "staged\n")
            try await repo.git("add", "other")
            let status = try await repo.status()
            let checked = try await repo.checking(repo.snapshot(), status: status)
            let selection = status.changes(in: .untracked)
            let preview = try await checked.previewCommit(selection)
            #expect(try await preview.diff(preview.included[0]).added == 3)
            let first = try await checked.commit(selection, message: "first", expectedHead: nil, preview: preview)
            #expect(try await preview.matchesCommit(first.commit))
            #expect(try await repo.git("ls-tree", "--name-only", "HEAD") == "source")

            try await repo.git("mv", "source", "renamed")
            try repo.write("renamed", "first\nsecond\nthird\nfourth\n")
            let updated = try await repo.status()
            let second = try await repo.checking(repo.snapshot(), status: updated)
            let renamed = updated.changes.filter { $0.path == "renamed" }
            let combined = try await second.previewCommit(renamed)
            #expect(combined.included.count == 1 && combined.included[0].originalPath == "source")
            #expect(try await combined.diff(combined.included[0]).added == 1)
            let result = try await second.commit(renamed, message: "second", expectedHead: first.commit, preview: combined)
            #expect(try await combined.matchesCommit(result.commit))
            #expect(try await repo.git("ls-tree", "--name-only", "HEAD") == "renamed")
            #expect(try await repo.git("show", ":other") == "staged")
        }
    }

    @Test func externalStagingDuringCommitIsPreserved() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try repo.write("file", "base\n")
            let base = try await repo.commitAll("base")
            try repo.write("file", "reviewed\n")
            let status = try await repo.status(), checked = try await repo.checking(repo.snapshot(), status: status)
            let preview = try await checked.previewCommit(status.changes)
            let hook = repo.gitDirectory.appendingPathComponent("hooks/pre-commit")
            try "#!/bin/sh\nunset GIT_INDEX_FILE\necho external > file\ngit add file\n".write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
            let result = try await checked.commit(status.changes, message: "reviewed", expectedHead: base, preview: preview)
            #expect(result.indexIsStale)
            #expect(try await repo.git("show", "HEAD:file") == "reviewed")
            #expect(try await repo.git("show", ":file") == "external")
            #expect(repo.read("file") == "external\n")
        }
    }

    @Test func changedRemoteNeverReceivesPush() async throws {
        try await withSandbox { box in
            let repo = try await box.repository()
            try await repo.commitAll("initial")
            let a = box.root.appendingPathComponent("a.git"), b = box.root.appendingPathComponent("b.git")
            for url in [a, b] { try await repo.git("init", "--bare", "-q", url.path) }
            try await repo.git("remote", "add", "origin", a.path)
            let plan = try await repo.pushPlan()
            try await repo.git("remote", "set-url", "--push", "origin", b.path)
            await #expect(throws: GitWriteError.changed) { try await repo.push(plan) }
            for url in [a, b] { #expect(try await box.client.run(["for-each-ref"], in: url, access: .read).line.isEmpty) }
        }
    }
}
