import AppKit
@testable import ProjectKit
import SwiftUI
import Testing
@testable import WorkbenchKit
@testable import WorkspaceApp
import WorkspaceCore

extension OpenList {
    /// 相同标签和部分暂存样本。原版没有提交核对页，保留执行提交前最后一个可见界面。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKSPACE_COMPARISON_DIR"] != nil))
    func compareSurfaces() async throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["WORKSPACE_COMPARISON_DIR"]!)
        func render(_ window: NSWindow, _ name: String, _ appearance: NSAppearance.Name) async throws {
            window.appearance = NSAppearance(named: appearance)
            let view = try #require(window.contentView)
            for _ in 0..<4 {
                window.layoutIfNeeded()
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(35))
            }
            try #require(!window.isVisible)
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: folder.appendingPathComponent(name + ".png"))
        }

        let box = try await Fixture(projectName: "Atlas")
        defer { try? FileManager.default.removeItem(at: box.root) }
        try await box.git("init", "-q")
        try box.write("Sources/Route.swift", "let retries = 1\nlet timeout = 30\n")
        try box.write("Tests/RouteTests.swift", "let expected = 1\n")
        try await box.commit("路线")
        try await box.git("switch", "-qc", "feat/routes")
        try box.write("Sources/Route.swift", "let retries = 3\nlet timeout = 30\n")
        try box.write("Tests/RouteTests.swift", "let expected = 3\n")
        try await box.git("add", "-A")
        try box.write("Sources/Route.swift", "let retries = 3\nlet timeout = 60\n")
        let session = try await box.session()
        session.commit.message = "更新路线重试次数和对应测试"
        let root = box.project.path
        let harbor = box.root.appendingPathComponent("Harbor")
        try FileManager.default.createDirectory(at: harbor, withIntermediateDirectories: true)
        var layout = WorkspaceLayout()
        let origin = PanelDescriptor(kind: .terminal(directory: harbor.path))
        let win = layout.openWindow(origin)
        for tool in [ProjectView.git, .files, .terminal] {
            layout.addTab(PanelDescriptor(kind: .project(ProjectPane(path: root, view: tool))), in: win)
        }
        layout.focus(origin.id)
        try LayoutStore(paths: AppPaths(root: box.root.appendingPathComponent("support"))).save(layout)
        let app = App(box), desk = app.workbench!
        let palette = SearchPalette(launcher: app.launcher)
        let popup = palette.make()
        let field = try #require(popup.initialFirstResponder as? NSTextField)
        try #require(popup.makeFirstResponder(field))
        let selected = palette.model?.selected?.id
        palette.model?.move(1)
        #expect(palette.model?.selected?.id != selected && desk.focusedPanel == origin.id)
        #expect(field.currentEditor() === popup.firstResponder)
        try await render(popup, "switch", .darkAqua)
        palette.close()
        #expect(desk.focusedPanel == origin.id)
        await desk.shutdown()

        let panel = box.window(session, ProjectPane(path: root, view: .git))
        defer { panel.close() }
        let staged = try #require(session.status?.changes(in: .staged).first)
        panel.show(staged)
        await panel.changes.finishLoading()
        let head = session.snapshot.head
        for width in [884, 420] {
            let size = CGSize(width: width, height: 580)
            let holder = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
            #if UI_REFERENCE
            let page = ProjectGitView(model: panel)
            #else
            panel.actions.commit()
            await session.finishOperation()
            let pending = box.prompts.popLast()
            let prompt = try #require(pending)
            let review = try #require(prompt.review)
            await review.finishLoading()
            try #require(review.preview.included.count == 2 && review.preview.remaining.count == 1)
            let page = OperationPromptView(prompt: prompt, available: size, dismiss: {})
            #endif
            let compact = width == 420
            let view = NSHostingView(rootView: page
                .dynamicTypeSize(compact ? .accessibility2 : .large)
                .background(Color(nsColor: .windowBackgroundColor)))
            holder.contentView = view
            try await render(holder, "commit-\(width)", compact ? .accessibilityHighContrastDarkAqua : .aqua)
            #expect(view.frame.size == size)
            holder.contentView = nil
            #if !UI_REFERENCE
            review.stop()
            #endif
            try #require(session.snapshot.head == head && session.commit.selection.count == 2)
        }
    }
}
