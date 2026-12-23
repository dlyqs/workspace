import AppKit
import GitKit
@testable import ProjectKit
import Testing
@testable import WorkspaceApp
import WorkbenchKit
import WorkspaceCore

/// 项目与工作台窗口的装配。窗口只在内存中创建，从不显示。
@Suite(.serialized) @MainActor struct ProjectWindows {
    private func make(_ box: Fixture) -> (WorkbenchController, ProjectCoordinator) {
        var workbench: WorkbenchController!
        let coordinator = ProjectCoordinator(library: box.library) { workbench }
        workbench = WorkbenchController(
            file: JSONFile(url: box.root.appendingPathComponent("support/layout.json"), version: 1), showsWindows: false,
            makeContent: { panel in
                if case .terminal = panel.kind { return StubPanel(kind: panel.kind) }
                return coordinator.makeContent(panel) ?? StubPanel(kind: panel.kind)
            },
            makeSidebar: { _ = coordinator.model(for: $0); return NSView() }, makeToolbarView: { _ in NSView() })
        workbench.onWindowClosed = { coordinator.windowClosed($0) }
        workbench.defaultDirectory = { coordinator.directory(of: $0) }
        return (workbench, coordinator)
    }

    @Test func eachWindowKeepsItsProjectAndReusesPanels() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a.txt", "1\n")
            try box.write("b.txt", "2\n")
            try await box.commit("init")
            try box.write("a.txt", "2\n")
            var (workbench, coordinator) = make(box)
            workbench.restore()
            let first = try #require(workbench.focusedWindow), model = coordinator.model(for: first)
            #expect(model.session == nil)
            model.open(box.project.path)
            let session = try #require(model.session)
            session.trust()
            try await wait { session.status?.changes.count == 1 }
            #expect(workbench.layout.window(first)?.project == session.path)

            // 连续浏览文件只占用一个面板。
            model.host.openFile(session, session.path + "/a.txt", false)
            model.host.openFile(session, session.path + "/b.txt", false)
            let files = workbench.layout.panels.compactMap { workbench.content($0.id) as? FilePanel }
            #expect(files.count == 1 && files[0].title == "b.txt")
            #expect(model.host.currentFile() == session.path + "/b.txt")
            model.show(try #require(session.status?.changes.first))
            model.show(try #require(session.status?.changes.first))
            #expect(workbench.layout.panels.compactMap { workbench.content($0.id) as? ChangesPanel }.count == 1)
            model.showLog()
            model.showLog()
            #expect(workbench.layout.panels.filter { workbench.content($0.id) is GitPanel }.count == 1)

            // 第二个窗口有自己的当前项目，从未打开项目时不受影响。
            workbench.openWindow(.terminal(directory: nil))
            let second = try #require(workbench.focusedWindow)
            #expect(second != first && coordinator.model(for: second).session == nil)
            coordinator.model(for: second).open(box.project.path)
            #expect(coordinator.model(for: second).session === session)

            await workbench.shutdown()
            (workbench, coordinator) = make(box)
            workbench.restore()
            #expect(workbench.layout.windows.count == 2)
            #expect(workbench.layout.windows.allSatisfy { coordinator.directory(of: $0.id) == session.path })
            #expect(workbench.layout.panels.contains { $0.kind == .file(project: session.path, path: session.path + "/b.txt") })
            await workbench.shutdown()
        }
    }

    /// 旧版布局没有项目字段，必须仍能读取。
    @Test func olderLayoutsStillLoad() throws {
        var layout = WorkspaceLayout()
        layout.openWindow(PanelDescriptor(kind: .terminal(directory: "/tmp")))
        let data = try JSONEncoder().encode(layout)
        #expect(!String(decoding: data, as: UTF8.self).contains("project"))
        #expect(try JSONDecoder().decode(WorkspaceLayout.self, from: data) == layout)
    }
}

@MainActor private final class StubPanel: PanelContent {
    let view = NSView()
    let title = "占位"
    let restorableKind: PanelDescriptor.Kind
    var onChange: (() -> Void)?
    init(kind: PanelDescriptor.Kind) { restorableKind = kind }
}

@Suite @MainActor struct CodeLayout {
    /// 行号与底色按固定行高定位，必须与实际排版一致。
    @Test func everyLineHasTheSameHeight() throws {
        let samples = ["plain", "", "中文与 English", "表情 👩‍👩‍👧 é", "\tآلعربية", "ไทย ๆ", String(repeating: "长", count: 9000)]
        let container = CodeContainer()
        container.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        container.show(CodeContent(file: (0..<70).map { samples[$0 % samples.count] }.joined(separator: "\r\n")), identity: "x")
        let layout = try #require(container.textView.layoutManager), text = container.textView.string as NSString
        layout.ensureLayout(for: container.textView.textContainer!)
        var line = 0
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) { _, _, range, _ in
            let glyph = layout.glyphIndexForCharacter(at: min(range.location, text.length - 1))
            let frame = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            #expect(abs(frame.minY - CGFloat(line) * CodeContainer.lineHeight) < 0.01, "第 \(line + 1) 行")
            line += 1
        }
        #expect(line == 70)
    }

    @Test func largeFilesAppearQuickly() async throws {
        let text = String(repeating: "let value = 12345 // 一行普通的源码内容\n", count: 200_000)
        #expect(text.utf8.count > 9 << 20)
        let start = ContinuousClock.now
        let content = CodeContent(file: text), built = ContinuousClock.now
        let container = CodeContainer()
        container.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        container.show(content, identity: "x")
        let image = try #require(container.bitmapImageRepForCachingDisplay(in: container.bounds))
        container.cacheDisplay(in: container.bounds, to: image)
        print("10 MiB 源码：后台准备 \(built - start)，主线程首屏 \(ContinuousClock.now - built)")
        #expect(content.lineCount == 200_001)
    }
}
