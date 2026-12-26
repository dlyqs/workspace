import AppKit
@testable import ProjectKit
import Testing
import WorkspaceCore

@Suite(.serialized) @MainActor struct FileSearchTests {
    @Test func rankingAndLiteralColon() {
        let names = ["Sources/ProjectWindowModel.swift", "Sources/One Swift.swift", "源码/你好.txt",
                     "lib/main.swift", "app/main.swift", "main.swift", "main.swift:5", "A/Maintain.swift", "B/Xmain.swift"]
        let entries = names.map(FileCandidate.init)
        func matches(_ query: String) -> [FileMatch] {
            FileQuery(query).matches(entries, recent: [RecentFile(path: "lib/main.swift", line: 1)], limit: 50, keeping: nil)
        }
        #expect(matches("MAIN.swift").map(\.path) == ["main.swift", "lib/main.swift", "app/main.swift", "main.swift:5", "B/Xmain.swift"])
        #expect(matches("main.swift:5").first == FileMatch(path: "main.swift:5", line: nil))
        #expect(matches("app/main.swift:5") == [FileMatch(path: "app/main.swift", line: 5)])
        #expect(matches("PWinM").first?.path == names[0])
        #expect(matches("one swift").first?.path == names[1])
        #expect(matches("源/你好").first?.path == names[2])
        #expect(matches("main/lib").isEmpty)
        #expect(matches("main").last?.path == "B/Xmain.swift")
        #expect(!ProjectFiles.valid("../bad") && !ProjectFiles.valid("lib/.git/index") && !ProjectFiles.valid("/tmp/a"))
        #expect(ProjectFiles.relative("/project2/item", in: "/project") == nil)
        #expect(ProjectFiles.broad("/") && ProjectFiles.broad(FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path))
    }

    @Test func plainFolderAndIncrementalChanges() async throws {
        try await withFixture { box in
            let long = Array(repeating: String(repeating: "a", count: 120), count: 6).joined(separator: "/") + "/长文件.swift"
            for path in ["A/B/main.swift", "A/C/main.swift", "node_modules/ignored.swift", ".build/test", long] { try box.write(path, "第一行\n第二行") }
            let root = box.project.path
            let manager = FileManager.default
            try manager.createSymbolicLink(atPath: root + "/alias", withDestinationPath: root + "/A")
            try manager.createSymbolicLink(atPath: root + "/bad", withDestinationPath: root + "/not-found")
            try manager.createSymbolicLink(atPath: root + "/linked", withDestinationPath: root + "/A/B/main.swift")
            #expect(mkfifo(root + "/pipe", 0o600) == 0)
            let session = try await box.session(trusted: false)
            let one = FileSearch(session: session), two = FileSearch(session: session)
            defer { one.close(); two.close() }
            try await wait { !session.fileIndex.scanning && one.results.count == 3 }
            #expect(session.tree.expanded.isEmpty && one.results.contains { $0.path == long })
            let opening = try FileOpening.prepare(FileMatch(path: long, line: 2), root: root)
            #expect(opening.isCurrent(in: root))
            one.query = "main"
            two.query = "长文件"
            try await wait { one.results.count == 2 && two.results.count == 1 }
            one.move(1)
            #expect(one.selected?.path == "A/C/main.swift" && two.selected?.path == long)
            try box.write("A/A/main.swift", "x")
            try await wait { one.results.count == 3 }
            #expect(one.selected?.path == "A/C/main.swift")
            try manager.moveItem(atPath: root + "/A/B", toPath: root + "/A/D")
            try manager.removeItem(atPath: root + "/A/A")
            try await wait { one.results.map(\.path) == ["A/C/main.swift", "A/D/main.swift"] }
            two.includeIgnored = true
            two.query = "ignored"
            try await wait { two.selected?.path == "node_modules/ignored.swift" }
            one.query = "ignored"
            try await wait { !one.searching }
            #expect(one.results.isEmpty)
            try manager.removeItem(atPath: root + "/" + long)
            try manager.createSymbolicLink(atPath: root + "/" + long, withDestinationPath: root + "/A/D/main.swift")
            #expect(!opening.isCurrent(in: root))
            for path in ["alias/C/main.swift", "linked", "bad", "pipe", long, "../.gitconfig"] {
                #expect(throws: FileOpening.Failure.self) { try FileOpening.prepare(FileMatch(path: path, line: nil), root: root) }
            }
        }
    }

    @Test func gitTrustAndNestedProject() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("outside.swift", "x")
            try box.write("nested/a.swift", "a")
            try box.write("nested/b.swift", "b")
            try await box.commit("initial")
            try box.write("nested/untracked.swift", "u")
            try box.write("nested/ignored.swift", "i")
            try box.write(".gitignore", "ignored.swift\n")
            try FileManager.default.removeItem(at: box.project.appendingPathComponent("nested/b.swift"))
            let inner = try #require(box.library.open(box.project.path + "/nested"))
            try await wait { inner.isLoaded }
            let search = FileSearch(session: inner)
            defer { search.close() }
            try await wait { !inner.fileIndex.scanning }
            #expect(search.results.map(\.path) == ["a.swift", "ignored.swift", "untracked.swift"])
            #expect(!inner.isTrusted && !inner.fileIndex.usesGit)
            inner.trust()
            try await wait { !inner.fileIndex.scanning }
            #expect(inner.fileIndex.usesGit)
            #expect(search.results.map(\.path) == ["a.swift", "untracked.swift"])
            search.includeIgnored = true
            try await wait { search.results.count == 3 }
            let outer = try await box.session()
            let other = FileSearch(session: outer)
            defer { other.close() }
            try await wait { !outer.fileIndex.scanning }
            #expect(other.results.contains { $0.path == "outside.swift" } && !other.results.contains { $0.path.contains("ignored") })
            #expect(outer.fileIndex !== inner.fileIndex)
        }
    }

    @Test func recentFilesAndPositions() async throws {
        try await withFixture { box in
            for index in 1...32 { try box.write("目录/\(index).txt", "a\nb\nc\nd") }
            let session = try await box.session(trusted: false)
            let file = session.path + "/目录/1.txt"
            let restored = box.window(session, ProjectPane(path: session.path, view: .files, file: file))
            restored.loadSavedFile()
            await restored.viewer?.finishLoading()
            #expect(session.recentFiles.isEmpty)
            for index in 1...32 { restored.showFile(session.path + "/目录/\(index).txt"); await restored.viewer?.finishLoading() }
            #expect(session.recentFiles.count == 30 && session.recentFiles.last?.path == "目录/3.txt")
            restored.showFile(file)
            await restored.viewer?.finishLoading()
            restored.viewer?.scrolled(3)
            restored.showFile(session.path + "/目录/6.txt")
            await restored.viewer?.finishLoading()
            restored.showFile(file)
            await restored.viewer?.finishLoading()
            #expect(restored.viewer?.jump?.line == 3)
            #expect(session.recentFiles.first == RecentFile(path: "目录/1.txt", line: 3))
            restored.close()
            let paths = AppPaths(root: box.root.appendingPathComponent("support"))
            let fresh = ProjectLibrary(paths: paths, client: nil)
            #expect(fresh.records.first?.recentFiles == session.recentFiles)
            let search = FileSearch(session: session)
            defer { search.close() }
            #expect(search.selected?.path == "目录/1.txt")
            try FileManager.default.removeItem(atPath: file)
            try await wait { search.missing.contains("目录/1.txt") }
            search.remove("目录/1.txt")
            #expect(session.recentFiles.count == 29)
            search.remove()
            #expect(session.recentFiles.isEmpty)
            session.remember(session.path + "/目录/6.txt", line: 1)
            box.library.forget(session.path)
            #expect(session.recentFiles.isEmpty && box.library.records.isEmpty)
            session.remember(session.path + "/目录/7.txt", line: 1)
            #expect(session.recentFiles.count == 1 && ProjectLibrary(paths: paths, client: nil).records.isEmpty)
        }
    }

    @Test func latestQueryWinsAndLastPanelReleasesTheIndex() async throws {
        try await withFixture { box in
            try box.write("a.swift", "a")
            try box.write("b.swift", "b")
            let session = try await box.session(trusted: false)
            let first = box.window(session), second = box.window(session)
            let search = FileSearch(session: session)
            try await wait { !session.fileIndex.scanning }
            for _ in 0..<20 { search.query = "a"; search.query = "b" }
            try await wait { search.selected?.path == "b.swift" }
            search.query = ".swift"
            try await wait { search.results.count == 2 }
            search.move(1)
            try FileManager.default.removeItem(at: box.project.appendingPathComponent("b.swift"))
            try await wait { search.results.count == 1 }
            #expect(search.selected == nil && search.status.contains("失效"))
            search.close()
            first.close()
            #expect(session.fileIndex.listing.entries.count == 1)
            second.close()
            #expect(session.fileIndex.listing.entries.isEmpty && !session.fileIndex.scanning)
            let reopened = FileSearch(session: session)
            try await wait { reopened.results.count == 1 }
            reopened.close()
        }
    }

    @Test func deniedDirectoryAndTruncatedFileAreRecoverable() async throws {
        try await withFixture { box in
            let folder = box.project.appendingPathComponent("private")
            try box.write("private/secret.txt", "hidden")
            try box.write("large.txt", String(repeating: "1234567890", count: 1_048_577) + "\nlast")
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            let session = try await box.session(trusted: false)
            let search = FileSearch(session: session)
            defer { search.close() }
            try await wait { !session.fileIndex.scanning }
            if geteuid() != 0 { #expect(search.status.contains("跳过")) }
            #expect(throws: FileOpening.Failure.self) {
                try FileOpening.prepare(FileMatch(path: "large.txt", line: 2), root: session.path)
            }
        }
    }

    @Test func validatesLinesAndHighlightsWithoutSelecting() async throws {
        try await withFixture { box in
            try box.write("test.swift", String(repeating: "x\r\n", count: 110))
            try box.write("report.md", "A\nB\nC\nD")
            let session = try await box.session(trusted: false)
            for line in [0, 112] {
                #expect(throws: FileOpening.Failure.self) { try FileOpening.prepare(FileMatch(path: "test.swift", line: line), root: session.path) }
            }
            let panel = box.window(session)
            panel.showFile(try FileOpening.prepare(FileMatch(path: "test.swift", line: 80), root: session.path))
            let viewer = try #require(panel.viewer)
            guard case let .text(content, _) = viewer.state else { Issue.record("未载入"); return }
            let view = CodeContainer()
            view.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
            view.show(content, identity: viewer.path)
            view.follow(viewer.jump)
            #expect(view.topLine == 80 && view.textView.highlightedLine == 80 && view.textView.selectedRange().length == 0)
            panel.showFile(try FileOpening.prepare(FileMatch(path: "report.md", line: 3), root: session.path))
            #expect(viewer.mode == .source && viewer.jump?.line == 3)
            panel.close()
        }
    }
}
