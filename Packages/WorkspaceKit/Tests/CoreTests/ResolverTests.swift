import Foundation
import Testing
@testable import WorkspaceCore

@Suite struct ExecutableTrust {
    @Test func worldWritableFilesAndRelativePathsAreIgnored() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try AppPaths.createPrivateDirectory(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let tool = directory.appendingPathComponent("tool")
        try Data("#!/bin/sh\n".utf8).write(to: tool)
        let resolver = ExecutableResolver(directories: [directory.path])
        #expect(resolver.resolve("tool") == nil)
        chmod(tool.path, 0o755)
        #expect(resolver.resolve("tool") == tool)
        chmod(tool.path, 0o757)
        #expect(resolver.resolve("tool") == nil)
        #expect(!ExecutableResolver(home: "/h", inheritedPath: "bin:/usr/bin").directories.contains("bin"))
    }

    @Test func damagedFileIsKeptAside() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try AppPaths.createPrivateDirectory(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = JSONFile<[Int]>(url: directory.appendingPathComponent("x.json"), version: 1)
        try file.save([1, 2])
        guard case .loaded([1, 2]) = file.load() else { Issue.record("round trip"); return }
        try Data("{broken".utf8).write(to: file.url)
        guard case let .quarantined(backup) = file.load() else { Issue.record("quarantine"); return }
        #expect(try String(contentsOf: backup, encoding: .utf8) == "{broken")
    }
}
