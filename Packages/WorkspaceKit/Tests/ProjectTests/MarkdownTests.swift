import AppKit
@testable import ProjectKit
@testable import ReaderKit
import SwiftUI
import Testing
@testable import WorkspaceApp
import WorkbenchKit
import WorkspaceCore

private let longText = (1...300).map { "## 第 \($0) 节\n\n用于检查位置的正文，内容 text \($0)。\n\n- 项目\n- 项目\n" }.joined(separator: "\n")

@Suite(.serialized) @MainActor struct MarkdownPanels {
    private func container(_ text: String, mode: MarkdownMode, width: CGFloat = 900) async -> (MarkdownContainer, MarkdownSource) {
        let view = MarkdownContainer(), source = MarkdownSource(text)
        view.frame = NSRect(x: 0, y: 0, width: width, height: 500)
        show(view, source, mode)
        view.layoutSubtreeIfNeeded()
        await view.reader.finishLoading()
        return (view, source)
    }

    private func show(_ view: MarkdownContainer, _ source: MarkdownSource, _ mode: MarkdownMode, identity: String = "a.md") {
        view.show(CodeContent(file: source.text), source: source, mode: mode, identity: identity, resources: .init(directory: "/", root: "/"))
    }

    @Test func modesShareOnePosition() async throws {
        let (view, source) = await container(longText, mode: .reading)
        #expect(view.reader.textView.accessibilityLabel() == "阅读内容")
        #expect(view.code.textView.accessibilityLabel() == "Markdown 源码")
        let line = source.headings[200].line
        view.follow(.init(line: line))
        #expect(abs(try #require(view.reader.topLine) - Double(line)) < 1 && view.code.isHidden)
        for _ in 0..<5 {
            for mode in [MarkdownMode.source, .split, .reading] {
                show(view, source, mode)
                view.layoutSubtreeIfNeeded()
                #expect(view.line == Double(line))
                if mode != .reading { #expect(abs(view.code.topLine - Double(line)) < 0.1) }
                if mode != .source { #expect(abs(try #require(view.reader.topLine) - Double(line)) < 1) }
            }
        }
        // 并排时滚动一侧，另一侧跟随。
        show(view, source, .split)
        view.layoutSubtreeIfNeeded()
        let target = CGFloat(source.headings[50].line - 1) * CodeContainer.lineHeight
        let scroll = try #require(view.code.textView.enclosingScrollView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: target))
        #expect(abs(try #require(view.reader.topLine) - Double(source.headings[50].line)) < 1)
        // 窄面板改为上下排列。
        view.frame.size.width = 400
        view.layoutSubtreeIfNeeded()
        #expect(view.code.frame.width == 400 && view.reader.frame.minY > view.code.frame.maxY)
    }

    @Test func externalEditsKeepTheHeading() async throws {
        let (view, source) = await container(longText, mode: .split)
        view.follow(.init(line: source.headings[120].line))
        view.code.textView.setSelectedRange((view.code.textView.string as NSString).range(of: "text 121。"))
        #expect(view.line == Double(source.headings[120].line))
        let edited = MarkdownSource("# 新增\n\n" + String(repeating: "一段\n\n", count: 30) + longText)
        show(view, edited, .split)
        await view.reader.finishLoading()
        let line = Double(try #require(edited.headings.first { $0.title == "第 121 节" }).line)
        #expect(view.line == line)
        #expect(abs(view.code.topLine - line) < 0.1)
        #expect(abs(try #require(view.reader.topLine) - line) < 1)
        #expect((view.code.textView.string as NSString).substring(with: view.code.textView.selectedRange()) == "text 121。")
        // 换成另一个文件时回到开头。
        show(view, MarkdownSource(longText), .split, identity: "b.md")
        #expect(view.line == 1 && view.code.topLine == 1)
    }

    @Test func linksOpenInsideAndAskOutside() async throws {
        try await withFixture { box in
            try box.write("README.md", "# 说明\n\n[下](docs/guide.md#二)\n")
            try box.write("docs/guide.md", "# 一\n\n## 二\n")
            let outside = box.root.appendingPathComponent("outside.md")
            try Data("# 外\n".utf8).write(to: outside)
            let before = try Data(contentsOf: box.project.appendingPathComponent("README.md"))
            let session = try await box.session(trusted: false)
            let model = FileViewerModel(session: session, path: session.path + "/README.md")
            var asked: [MarkdownTarget] = []
            model.onConfirm = { asked.append($0) }
            await model.finishLoading()
            #expect(model.markdown?.headings.map(\.title) == ["说明"])
            model.follow("docs/guide.md#二")
            await model.finishLoading()
            #expect(model.path == session.path + "/docs/guide.md" && model.jump?.line == 3)
            model.follow("#一")
            #expect(model.jump?.line == 1 && asked.isEmpty)
            model.follow("https://example.com")
            model.follow("../../outside.md")
            #expect(asked.count == 2 && model.path.hasSuffix("guide.md"))
            model.confirmed(outside.path, anchor: nil)
            await model.finishLoading()
            #expect(model.markdown?.headings.map(\.title) == ["外"])
            // 项目外的文件也会随外部修改刷新。
            try await Task.sleep(for: .milliseconds(400))
            try Data("# 改\n".utf8).write(to: outside)
            try await wait { model.markdown?.headings.map(\.title) == ["改"] }
            #expect(try Data(contentsOf: box.project.appendingPathComponent("README.md")) == before)
            model.close()
        }
    }

    @Test func finderOpensTheSameFile() async throws {
        try await withFixture { box in
            try box.write("a.md", "# 甲\n")
            let other = box.root.appendingPathComponent("别处/b.md")
            try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# 乙\n".utf8).write(to: other)
            var workbench: WorkbenchController!
            let coordinator = ProjectCoordinator(library: box.library) { workbench }
            workbench = WorkbenchController(
                store: LayoutStore(url: box.root.appendingPathComponent("support/layout-v2.json")), showsWindows: false,
                makeContent: { coordinator.makeContent($0) ?? PlainPanel(kind: $0.kind) })
            workbench.restore()
            coordinator.open(box.project.path)
            @MainActor func panels() -> [ProjectPanel] { workbench.contents.compactMap { $0 as? ProjectPanel } }
            let model = panels()[0].model
            coordinator.openDocument(box.project.appendingPathComponent("a.md"))
            #expect(panels().count == 1 && model.view == .files && coordinator.markdown === model.viewer)
            coordinator.openDocument(other)
            #expect(panels().count == 2)
            #expect(panels()[1].model.file == other.path && panels()[1].model.session.path == other.deletingLastPathComponent().path)
            // 打开单个文件不改变已有窗口和最近项目。
            #expect(model.file == model.session.path + "/a.md" && box.library.records.map(\.path) == [model.session.path])
            coordinator.openDocument(box.project.appendingPathComponent("a.md"))
            #expect(panels().count == 2 && coordinator.current === model)
            // 固定为终端的窗口不显示文件，另开窗口。
            model.select(.terminal)
            model.togglePin()
            coordinator.openDocument(box.project.appendingPathComponent("a.md"))
            #expect(panels().count == 3 && model.view == .terminal)
            await workbench.shutdown()
        }
    }

    /// 离屏排版。设置 WORKSPACE_RENDER_DIR 可导出图片检查。
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func readerLaysOut(appearance: NSAppearance.Name) async throws {
        try await withFixture { box in
            let image = NSImage(size: NSSize(width: 480, height: 90), flipped: false) { rect in
                NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: rect, angle: 0)
                return true
            }
            let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: box.project.appendingPathComponent("图.png"))
            try box.write("示例.md", markdownSample)
            let session = try await box.session(trusted: false)
            let model = FileViewerModel(session: session, path: session.path + "/示例.md")
            await model.finishLoading()
            for (name, mode, size) in [("md-reading", MarkdownMode.reading, NSSize(width: 820, height: 1500)), ("md-split", .split, NSSize(width: 1000, height: 640)),
                                       ("md-narrow", .reading, NSSize(width: 360, height: 700)), ("md-source", .source, NSSize(width: 600, height: 400))] {
                model.mode = mode
                let hosting = NSHostingView(rootView: FileView(model: model))
                hosting.frame = NSRect(origin: .zero, size: size)
                let holder = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: true)
                holder.isReleasedWhenClosed = false
                holder.appearance = NSAppearance(named: appearance)
                holder.contentView = hosting
                var output = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                // 图片在首次绘制时才解码。
                for _ in 0..<6 {
                    hosting.layoutSubtreeIfNeeded()
                    output = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                    hosting.cacheDisplay(in: hosting.bounds, to: output)
                    try await Task.sleep(for: .milliseconds(60))
                }
                if let directory = ProcessInfo.processInfo.environment["WORKSPACE_RENDER_DIR"] {
                    let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(appearance == .aqua ? "light" : "dark").png")
                    try output.representation(using: .png, properties: [:])?.write(to: url)
                }
            }
            model.close()
        }
    }
}

@MainActor private final class PlainPanel: PanelContent {
    let view = NSView()
    let title = "占位"
    let restorableKind: PanelDescriptor.Kind
    var onChange: (() -> Void)?
    init(kind: PanelDescriptor.Kind) { restorableKind = kind }
}

private let markdownSample = """
---
title: 样本
---

# Workspace 使用说明

原生 macOS 工作台，支持 **多窗分屏**、*本地终端* 与 `ssh` 连接。中文与 English 混排时
折行不应多出空格，~~旧说明~~ 见[另一份文档](docs/a.md)。

![渐变图](图.png)

## 安装

1. 克隆仓库
2. 运行构建脚本
   - 需要命令行工具
   - 不需要 Xcode
3. 打开应用

- [x] 已完成的事项
- [ ] 待办事项

```bash
Scripts/build-app.sh   # 生成 dist/Workspace.app
Scripts/test.sh

echo "一行很长的命令，用来检查代码块内的换行表现是否正常，不应该超出面板宽度而看不到末尾的内容"
```

> 引用的第一段。
>
> > 更深一层的引用
>
> 回到外层。

### 数据

| 路径 | 职责 | 数量 |
|:-----|:----:|-----:|
| `Core/` | 布局、进程与账号模型 | 12 |
| `Reader/` | Markdown 解析和排版，单元格内容较长时应在单元格内换行 | 6 |

---

<div align="center">原始 HTML 只显示文字</div>

![远程](https://example.com/a.png) 与 ![缺失](none.png)

结尾段落。
"""
