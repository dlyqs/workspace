import AppKit
@testable import ReaderKit
import Testing

private func render(_ text: String, resources: MarkdownResources = .init(directory: "/nowhere", root: "/nowhere")) -> MarkdownSegment {
    let text0 = NSMutableAttributedString()
    var anchors: [MarkdownSegment.Anchor] = []
    MarkdownRenderer.render(MarkdownSource(text), resources: resources) { segment in
        anchors += segment.anchors.map { .init(location: $0.location + text0.length, length: $0.length, line: $0.line, endLine: $0.endLine) }
        text0.append(segment.text)
        return true
    }
    return MarkdownSegment(text: text0, anchors: anchors)
}

private func temporaryFolder() throws -> URL {
    let path = try #require(MarkdownResources.real(NSTemporaryDirectory()))
    let url = URL(fileURLWithPath: path).appendingPathComponent("ws-reader-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func png(_ width: Int, _ height: Int) throws -> Data {
    let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    for x in 0..<width { for y in 0..<height { image.setColor(.systemOrange, atX: x, y: y) } }
    return try #require(image.representation(using: .png, properties: [:]))
}

let sample = """
---
title: 样本
---
# 标题 *一*

第一段中文
折行，与 English
mixed。含 **粗体**、`code`、~~删除~~ 和 [链接](other.md#二)。

## 二

- 项目
  - 子项
- [x] 完成
- [ ] 待办

3. 三
4. 四

> 引用
> > 更深

```swift
let a = 1

let b = 2
```

| 左 | 右 |
|:--|--:|
| 1 | 2 |
| 空 |  |

<script>alert(1)</script>

<!-- 注释 -->

---

## 二

结尾
"""

private func hostileSamples() -> [String] {
    func many(_ text: String, _ count: Int) -> String { String(repeating: text, count: count) }
    var samples = [many(">", 100_000) + " x", many("- ", 50_000) + "x", many("[", 100_000)]
    samples.append(many("*a _b ", 20_000) + many("c_ d* ", 20_000))
    samples.append(many("![", 5000) + "x" + many("](a.png)", 5000))
    samples.append(many("| a ", 3000) + "|\n" + many("|---", 3000) + "|\n")
    return samples
}

@Suite struct Rendering {
    @Test func structureAndLines() throws {
        let source = MarkdownSource(sample), result = render(sample), text = result.text.string
        #expect(source.headings.map(\.title) == ["标题 一", "二", "二"])
        #expect(source.headings.map(\.slug) == ["标题-一", "二", "二-1"])
        let lines = sample.components(separatedBy: "\n")
        #expect(source.headings.allSatisfy { lines[$0.line - 1].hasPrefix("#") })
        // 中文折行不产生空格，英文折行保留。
        #expect(text.contains("第一段中文折行，与 English mixed。"))
        for part in ["•\t项目", "◦\t子项", "☑\t完成", "☐\t待办", "3.\t三", "4.\t四", "title: 样本", "let a = 1\n\nlet b = 2", "<script>alert(1)</script>"] {
            #expect(text.contains(part), "\(part)")
        }
        #expect(!text.contains("注释") && !text.contains("**"))
        // 锚点连续覆盖全文，并按行号递增。
        #expect(result.anchors.reduce(0) { $1.location == $0 ? $0 + $1.length : -1 } == result.text.length)
        #expect(zip(result.anchors, result.anchors.dropFirst()).allSatisfy { $0.line <= $1.line })
        let code = try #require(result.anchors.first { (text as NSString).substring(with: NSRange(location: $0.location, length: $0.length)).hasPrefix("let a") })
        #expect(lines[code.line - 1] == "```swift" && lines[code.endLine - 1] == "```")

        func attribute(_ key: NSAttributedString.Key, _ needle: String) -> Any? {
            result.text.attribute(key, at: (text as NSString).range(of: needle).location, effectiveRange: nil)
        }
        #expect(attribute(.link, "链接") as? String == "other.md#二")
        #expect(attribute(.strikethroughStyle, "删除") != nil)
        let cell = try #require((attribute(.paragraphStyle, "左") as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock)
        #expect(cell.table.numberOfColumns == 2)
    }

    @Test func windowsLineEndingsKeepLineNumbers() {
        let source = MarkdownSource("a\r\n\r\n# 标题\r\n")
        #expect(source.headings.first?.line == 3 && source.headings.first?.title == "标题")
    }

    /// 后台线程的栈很小，恶意嵌套不能使应用崩溃。
    @Test(.timeLimit(.minutes(1)), arguments: hostileSamples()) func hostileNestingIsHarmless(_ text: String) {
        #expect(render(text).text.length > 0)
    }

    @Test func largeTablesBatchCompleteBlocks() throws {
        let rows = (1...449).map { "| \($0) | 二 |\n" }.joined()
        let source = MarkdownSource("| 甲 | 乙 |\n|---|---|\n" + rows)
        let resources = MarkdownResources(directory: "/", root: "/")
        var parts: [MarkdownSegment] = []
        MarkdownRenderer.render(source, resources: resources, size: 256) {
            if $0.text.length > 0 { parts.append($0) }
            return true
        }
        try #require(parts.count == 3)
        #expect(parts.map(\.isLast) == [false, false, true])
        var whole: [MarkdownSegment] = []
        MarkdownRenderer.render(source, resources: resources) { whole.append($0); return true }
        #expect(whole.count == 1 && whole[0].isLast)
        #expect(parts.map(\.text.string).joined() == render(source.text).text.string)
        #expect(parts[0].anchors.last?.endLine == 201)
        #expect(parts[1].anchors.first?.line == 202)
        #expect(parts[1].anchors.last?.endLine == 401)
        #expect(parts[2].anchors.first?.line == 402)
        var delivered = 0
        MarkdownRenderer.render(source, resources: resources, size: 256) { _ in
            delivered += 1
            return false
        }
        #expect(delivered == 1)
    }

    @Test func longProseDeliversTheFirstScreenEarly() throws {
        let source = MarkdownSource(String(repeating: "开头 **正文** 结尾\n\n", count: 10_000))
        var pieces: [MarkdownSegment] = []
        MarkdownRenderer.render(source, resources: .init(directory: "/", root: "/")) { pieces.append($0); return true }
        try #require(pieces.count >= 3)
        #expect((8192..<8208).contains(pieces[0].text.length))
        #expect(pieces[1].text.length >= 40_000)
        #expect(pieces.map(\.text.string).joined() == String(repeating: "开头 正文 结尾\n", count: 10_000))
    }

    @Test func segmentsJoinIntoTheSameText() {
        let text = String(repeating: sample.components(separatedBy: "---\n").dropFirst(2).joined(separator: "---\n") + "\n\n", count: 40)
        var pieces: [MarkdownSegment] = []
        MarkdownRenderer.render(MarkdownSource(text), resources: .init(directory: "/", root: "/"), size: 1000) { pieces.append($0); return true }
        #expect(pieces.count > 5)
        #expect(pieces.map(\.text.string).joined() == render(text).text.string)
        var count = 0
        MarkdownRenderer.render(MarkdownSource(text), resources: .init(directory: "/", root: "/"), size: 1000) { _ in count += 1; return false }
        #expect(count == 1)
    }
}

@Suite struct Targets {
    @Test func linksAreClassified() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("项目"), docs = project.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("secret.md"))
        try Data("x".utf8).write(to: project.appendingPathComponent("a b.md"))
        try FileManager.default.createSymbolicLink(at: docs.appendingPathComponent("link.md"), withDestinationURL: root.appendingPathComponent("secret.md"))
        let resources = MarkdownResources(directory: docs.path, root: project.path)
        #expect(resources.target("#二") == .anchor("二"))
        #expect(resources.target("../a%20b.md#x") == .file(path: project.path + "/a b.md", anchor: "x", isInside: true))
        // 相对路径、符号链接和绝对路径越出项目时都要标明。
        for link in ["../../secret.md", "link.md", "file://" + root.path + "/secret.md", root.path + "/secret.md"] {
            #expect(resources.target(link) == .file(path: root.path + "/secret.md", anchor: nil, isInside: false), "\(link)")
        }
        // 同名前缀的相邻目录不属于项目。
        #expect(resources.target("../../项目二/a.md") == .file(path: root.path + "/项目二/a.md", anchor: nil, isInside: false))
        #expect(resources.target("https://example.com/a") == .web(URL(string: "https://example.com/a")!))
        #expect(resources.target("//example.com/a") == .web(URL(string: "https://example.com/a")!))
        for link in ["javascript:alert(1)", "data:text/html,x", "x-apple.systempreferences:a", "https:", "file://server/share", "", "a%00b"] {
            #expect(resources.target(link) == .unsupported, "\(link)")
        }
    }

    @Test func imagesStayLocalAndAuthorized() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("p")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let image = try png(300, 100)
        try image.write(to: project.appendingPathComponent("ok.png"))
        try image.write(to: root.appendingPathComponent("outside.png"))
        try Data("not an image".utf8).write(to: project.appendingPathComponent("broken.png"))
        mkfifo(project.appendingPathComponent("pipe.png").path, 0o600)
        let text = "![好](ok.png) ![外](../outside.png) ![坏](broken.png) ![管](pipe.png) ![无](none.png) ![远](https://example.com/a.png)"
        var resources = MarkdownResources(directory: project.path, root: project.path)
        func attachments(_ segment: MarkdownSegment) -> Int { segment.text.string.count { $0 == "\u{FFFC}" } }
        let first = render(text, resources: resources)
        #expect(attachments(first) == 1)
        for part in ["在项目之外，点按显示：外", "图片无法显示：坏", "图片无法显示：管", "找不到图片：无", "远程图片未加载：远"] {
            #expect(first.text.string.contains(part), "\(part)")
        }
        resources.allowed = [root.path + "/outside.png"]
        #expect(attachments(render(text, resources: resources)) == 2)
    }
}

@Suite struct Positions {
    @Test @MainActor func destructionDisconnectsOwnedTextSystem() throws {
        let layout = try autoreleasepool {
            let view = ReaderView()
            let layout = try #require(view.textView.layoutManager)
            #expect(layout.textContainers.count == 1 && layout.textStorage != nil)
            return layout
        }
        #expect(layout.textContainers.isEmpty && layout.textStorage == nil)
    }

    @Test @MainActor func closeReleasesTextOnlyWhenDismantled() async throws {
        let view = ReaderView()
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 500)
        view.layoutSubtreeIfNeeded()
        let table = "| a | b |\n|---|---|\n| 1 | 2 |\n"
        for text in [table, String(repeating: "## 标题\n\n正文\n\n", count: 8000), table] {
            view.load(MarkdownSource(text), resources: .init(directory: "/", root: "/"), at: 1)
            await view.finishLoading()
            let storage = try #require(view.textView.textStorage)
            #expect((storage is ReaderStorage) == (text.utf8.count > ReaderView.exactLength))
            view.cancel()
            #expect(storage.length > 0 && view.isReady)
            view.close()
            #expect(storage.length == 0 && view.topLine == nil)
            #expect(!view.isReady && !view.isComplete)
        }
    }

    @Test func editsKeepTheNearestHeading() {
        let old = MarkdownSource("# 甲\n\n正文\n\n# 乙\n\n一\n\n二\n\n# 丙\n").headings
        let inserted = MarkdownSource("# 甲\n\n正文\n\n新增\n\n新增\n\n# 乙\n\n一\n\n二\n\n# 丙\n").headings
        #expect(MarkdownSource.relocate(7, from: old, to: inserted) == 11)
        // 标题被删除时退到上一个标题，章节变短时不越界。
        #expect(MarkdownSource.relocate(7, from: old, to: MarkdownSource("x\n\n# 甲\n\n# 丙\n").headings) == 3)
        #expect(MarkdownSource.relocate(9, from: old, to: MarkdownSource("# 甲\n\n# 乙\n\n# 丙\n").headings) == 5)
        #expect(MarkdownSource.relocate(7, from: old, to: []) == 7)
    }

    /// 长文档只排可见部分，位置允许相差几段，但来回跳转不能越偏越远。
    @Test @MainActor func longDocumentsStayClose() async throws {
        let text = (1...6000).map { "## 第 \($0) 节\n\n正文 text \(String(repeating: "内容 ", count: $0 % 30))\n\n- 项目\n" }.joined(separator: "\n")
        let source = MarkdownSource(text), view = ReaderView()
        #expect(text.utf8.count > ReaderView.exactLength)
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 500)
        view.layoutSubtreeIfNeeded()
        view.load(source, resources: .init(directory: "/", root: "/"), at: 1)
        // 目标尚未送达时先记下，送达后自动到位。
        view.scroll(toLine: Double(source.headings[5000].line))
        await view.finishLoading()
        for index in [5000, 10, 3000, 3000, 3000, 5990] {
            let line = Double(source.headings[index].line)
            view.scroll(toLine: line)
            #expect(abs(try #require(view.topLine) - line) < 20, "第 \(index) 节")
        }
    }

    @Test @MainActor func scrollingMatchesSourceLines() async throws {
        let text = (1...400).map { "## 第 \($0) 节\n\n这一段用于检查位置。\(String(repeating: "内容 text ", count: $0 % 40))\n\n```\n代码\n```\n\n- 项目\n" }.joined(separator: "\n")
        let source = MarkdownSource(text), view = ReaderView()
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 500)
        view.layoutSubtreeIfNeeded()
        // 首段送达前就能指定后面的位置。
        view.load(source, resources: .init(directory: "/", root: "/"), at: Double(source.headings[300].line))
        await view.finishLoading()
        for index in [300, 5, 399 - 20, 150, 0] {
            let line = Double(source.headings[index].line)
            view.scroll(toLine: line)
            let actual = try #require(view.topLine)
            #expect(abs(actual - line) < 1, "第 \(index) 节：\(actual) 与 \(line)")
        }
        // 改变宽度后顶部内容不变。
        let line = Double(source.headings[200].line)
        view.scroll(toLine: line)
        view.frame.size.width = 340
        view.layoutSubtreeIfNeeded()
        await view.finishReflow()
        #expect(view.textView.frame.width <= 340)
        #expect(abs(try #require(view.topLine) - line) < 2)
        // 外部修改后保留选区。
        view.textView.setSelectedRange((view.textView.string as NSString).range(of: "第 201 节"))
        view.load(MarkdownSource("新增\n\n" + text), resources: .init(directory: "/", root: "/"), at: line + 2)
        await view.finishLoading()
        #expect((view.textView.string as NSString).substring(with: view.textView.selectedRange()) == "第 201 节")
    }
}

extension Positions {
    @Test @MainActor func largeCodeTracksDeferredJumpAndWidth() async throws {
        let rows = (1...45_000).map { "let value = \($0) // 说明\n" }.joined()
        let source = MarkdownSource("```swift\n" + rows + "```\n")
        let resources = MarkdownResources(directory: "/", root: "/")
        var chunks: [MarkdownSegment] = []
        MarkdownRenderer.render(source, resources: resources) { chunks.append($0); return true }
        #expect(chunks.count > 50 && chunks.allSatisfy { $0.text.length < 16_384 })
        #expect(chunks.map(\.text.string).joined().hasPrefix(rows))
        var delivered = 0
        MarkdownRenderer.render(source, resources: resources) { _ in delivered += 1; return delivered < 2 }
        #expect(delivered == 2)
        let view = ReaderView()
        view.frame = NSRect(x: 0, y: 0, width: 620, height: 460)
        view.layoutSubtreeIfNeeded()
        view.load(source, resources: resources, at: 1)
        view.scroll(toLine: 18_000)
        view.scroll(toLine: 42_000)
        await view.finishLoading()
        var errors = [abs(try #require(view.topLine) - 42_000)]
        for line in [10, 11_111, 37_518, 808, 32_000] {
            view.scroll(toLine: Double(line))
            errors.append(abs(try #require(view.topLine) - Double(line)))
        }
        view.frame.size.width = 340
        view.layoutSubtreeIfNeeded()
        await view.finishReflow()
        errors.append(abs(try #require(view.topLine) - 32_000))
        print("代码块定位误差（行）", errors)
        #expect(errors.allSatisfy { $0 < 2 })
        view.load(source, resources: resources, at: 41_000)
        view.load(MarkdownSource("# 最后一次\n"), resources: resources, at: 1)
        await view.finishLoading()
        #expect(view.textView.string == "最后一次\n")
    }
}

extension Rendering {
    @Test func positionsMoveWithinASection() {
        let old = MarkdownSource("# 标题\n\n开头\n\n当前段落\n\n尾段\n")
        let revised = MarkdownSource("# 标题\n\n新增\n\n开头\n\n当前段落\n\n尾段\n")
        #expect(revised.relocatedLine(5, from: old) == 7)
        let ambiguous = MarkdownSource("# 标题\n\n当前段落\n\n中间\n\n当前段落")
        #expect(ambiguous.relocatedLine(5, from: old) == 5)
    }

    @Test @MainActor func attributedRangesCrossBatchBoundaries() {
        let storage = ReaderStorage()
        storage.appendPart(NSAttributedString(string: "😀\n", attributes: [.link: "#起点"]))
        storage.appendPart(NSAttributedString(string: "第二段", attributes: [.link: "#结束"]))
        var range = NSRange()
        #expect(storage.attribute(.link, at: 4, effectiveRange: &range) as? String == "#结束")
        #expect(range == NSRange(location: 3, length: 3))
        storage.setAttributes([.link: "#中间"], range: NSRange(location: 2, length: 2))
        #expect(storage.attributedSubstring(from: NSRange(location: 2, length: 2)).string == "\n第")
        #expect(storage.attribute(.link, at: 3, effectiveRange: nil) as? String == "#中间")
        storage.replaceCharacters(in: NSRange(location: 2, length: 2), with: "一")
        #expect(storage.string == "😀一二段")
        storage.reset()
        #expect(storage.length == 0 && storage.string.isEmpty)
    }
}
