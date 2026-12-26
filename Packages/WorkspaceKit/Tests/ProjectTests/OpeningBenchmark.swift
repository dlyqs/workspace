import AppKit
@testable import ProjectKit
import Testing
@testable import WorkbenchKit
@testable import WorkspaceApp
import WorkspaceCore

extension OpenList {
    /// 每次从保存的布局创建新窗口。三个目标都还未创建面板，Git 没有状态缓存。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKSPACE_OPEN_BENCH"] == "1"))
    func firstSelection() async throws {
        var samples: [String: [Double]] = [:]
        func record(_ key: String, from start: ContinuousClock.Instant) {
            samples[key, default: []].append((ContinuousClock.now - start) / .milliseconds(1))
        }
        func hasSource(_ view: NSView) -> Bool {
            if let code = view as? CodeContainer {
                return !view.isHiddenOrHasHiddenAncestor && code.textView.string.contains("let value100 = 42")
            }
            return view.subviews.contains { hasSource($0) }
        }

        for index in 0..<30 {
            let box = try await Fixture(projectName: "Atlas")
            defer { try? FileManager.default.removeItem(at: box.root) }
            try await box.git("init", "-q")
            try box.write("A.swift", (1...100).map { "let old\($0) = 0\n" }.joined())
            try await box.commit("初版")
            try box.write("A.swift", (1...100).map { "let value\($0) = 42\n" }.joined())
            let root = box.project.path, paths = AppPaths(root: box.root.appendingPathComponent("support"))
            try JSONFile<[ProjectRecord]>(url: paths.projectsFile, version: 1)
                .save([ProjectRecord(path: root, lastOpened: .now, isTrusted: true)])
            // 首次加载以新库读取预先保存的信任，不提前打开项目。
            let library = ProjectLibrary(paths: paths, client: box.client)
            var layout = WorkspaceLayout()
            let origin = PanelDescriptor(kind: .terminal(directory: root))
            let windowID = layout.openWindow(origin)
            let targets = [
                ("shell", PanelDescriptor(kind: .terminal(directory: root))),
                ("git", PanelDescriptor(kind: .project(ProjectPane(path: root, view: .git)))),
                ("file", PanelDescriptor(kind: .project(ProjectPane(path: root, view: .files, file: root + "/A.swift"))))
            ]
            for (_, target) in targets { layout.addTab(target, in: windowID) }
            layout.focus(origin.id)
            let store = LayoutStore(paths: paths)
            try store.save(layout)
            var desk: WorkbenchController!
            let projects = ProjectCoordinator(library: library) { desk }
            desk = WorkbenchController(store: store, showsWindows: false, makeContent: { item in
                if case let .terminal(directory) = item.kind { return TerminalPanel(directory: directory) }
                return projects.makeContent(item)!
            })
            desk.restore()
            let window = try #require(desk.window(windowID))
            window.setContentSize(NSSize(width: 1280, height: 800))
            window.layoutIfNeeded()
            try #require(!window.isVisible)
            for (name, item) in targets {
                try #require(desk.content(item.id) == nil)
                let start = ContinuousClock.now
                desk.reveal(item.id)
                record(name + "-select", from: start)
                window.layoutIfNeeded()
                let panel = try #require(desk.content(item.id))
                let responder = try #require(window.firstResponder as? NSView)
                try #require(desk.focusedPanel == item.id && responder.isDescendant(of: panel.focusView))
                try #require(!responder.isHiddenOrHasHiddenAncestor && panel.focusView.bounds.width > 0)
                record(name + "-focus", from: start)
                if let shell = panel as? TerminalPanel {
                    shell.session.send("echo CHECK$((6*7))\n")
                    try await waitForOpening { shell.session.text.contains("CHECK42") }
                } else {
                    let model = try #require(projects.current)
                    if name == "git" {
                        try #require(model.session.status == nil)
                        try await waitForOpening { model.session.status != nil }
                        record("git-status", from: start)
                        model.show(try #require(model.session.status?.changes.first))
                        await model.changes.finishLoading()
                    } else {
                        await model.viewer?.finishLoading()
                    }
                    try await waitForOpening {
                        window.layoutIfNeeded()
                        return hasSource(panel.view)
                    }
                }
                let view = panel.view
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                record(name + "-paint", from: start)
                try #require((window.firstResponder as? NSView)?.isDescendant(of: panel.focusView) == true)
            }
            await desk.shutdown()
            desk = nil
            if index == 0 { print("OPEN first", samples) }
        }
        for key in samples.keys.sorted() {
            let values = samples[key]!, sorted = values.sorted()
            print("OPEN \(key) n=\(values.count) first=\(values[0]) p50=\(sorted[14]) p95=\(sorted[28]) max=\(sorted[29])")
        }
    }

    private func waitForOpening(_ done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !done() {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(1))
        }
    }
}
