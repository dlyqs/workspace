import AppKit
import cmark_gfm
import cmark_gfm_extensions

/// 排版结果的一段，在顶层内容、独立表格或长代码的行边界处分开。创建后不再修改，可跨线程传递。
struct MarkdownSegment: @unchecked Sendable {
    struct Anchor: Equatable {
        /// 段内的字符位置与长度。
        var location: Int
        var length: Int
        /// 对应的源码行，含首尾。
        var line: Int
        var endLine: Int
    }

    var text: NSAttributedString
    var anchors: [Anchor]
    var isLast = false
}

/// 把 Markdown 排成原生富文本。在后台执行。
struct MarkdownRenderer {
    static let bodySize: CGFloat = 14
    private static let indent: CGFloat = 26
    /// 更深的嵌套不再缩进，避免内容被挤没。
    private static let deepest = 8
    private static let headingSizes: [CGFloat] = [26, 21, 17.5, 15.5, 14, 13]
    /// 表格须整体排版，过大时分成等宽的多段。
    private static let tableRows = 100

    private struct Style: Hashable {
        var bold = false, italic = false, strike = false, code = false, muted = false
        var size = MarkdownRenderer.bodySize
        var link: String?
    }

    private struct List { var isOrdered: Bool; var number: Int; var isTight: Bool }

    private let resources: MarkdownResources
    private var string = ""
    private var length = 0
    private var runs: [(range: NSRange, attributes: [NSAttributedString.Key: Any])] = []
    private var paragraphs: [(range: NSRange, style: NSParagraphStyle)] = []
    private var anchors: [MarkdownSegment.Anchor] = []
    private var styles: [Style: [NSAttributedString.Key: Any]] = [:]
    private var images: [String: ReaderImage?] = [:]

    private var bold = 0, italic = 0, strike = 0
    private var links: [String] = []
    private var headingLevel = 0
    private var isHeaderRow = false
    private var needsSoftBreak = false
    private var lists: [List] = []
    private var quotes: [NSTextBlock] = []
    private var quoteDepth = 0
    private var marker: String?
    private var paragraphStart = 0

    private var table: NSTextTable?
    private var tableRow = 0, tableColumn = 0, tableColumns = 0
    private var isLargeTable = false
    private var alignments: [NSTextAlignment] = []

    /// 正文首段只等几屏文字。此后每满 `size` 个字符交出一段，`emit` 返回 false 时停止。
    static func render(_ source: MarkdownSource, resources: MarkdownResources, size: Int = 40_000, emit: (MarkdownSegment) -> Bool) {
        var renderer = MarkdownRenderer(resources: resources)
        var target = source.text.utf8.count > ReaderView.exactLength ? min(size, 8192) : size
        if let front = source.frontMatter { renderer.code(front, line: 1, endLine: source.frontMatterLines) }
        CMark.parse(source.body) { root in
            var isActive = true
            CMark.walk(root) { event, node in
                guard !Task.isCancelled else { isActive = false; return false }
                if event == CMARK_EVENT_ENTER, cmark_node_get_type(node) == CMARK_NODE_CODE_BLOCK {
                    let text = CMark.literal(node)
                    if text.utf8.count > 16_384 {
                        target = size
                        isActive = renderer.longCode(text, node: node, emit: emit)
                        return isActive
                    }
                    let (line, end) = renderer.lines(node)
                    renderer.code(text, line: line, endLine: end)
                } else if event == CMARK_EVENT_ENTER { renderer.enter(node) } else { renderer.exit(node) }
                // 布局仍按百行独立分表。多个小表合并一次交付，避免每百行都触发
                // NSTextStorage 失效与重排。短单元格按段落数限量，长文本另外限长。
                if renderer.isLargeTable, renderer.table != nil, renderer.tableRow == Self.tableRows,
                   event == CMARK_EVENT_EXIT,
                   renderer.paragraphs.count >= size || renderer.length >= 128 << 10 {
                    target = size
                    isActive = emit(renderer.flush())
                    return isActive
                }
                guard renderer.length >= target, cmark_node_parent(node) == root, cmark_node_next(node) != nil,
                      event == CMARK_EVENT_EXIT || cmark_node_first_child(node) == nil else { return true }
                target = size
                isActive = emit(renderer.flush())
                return isActive
            }
            if isActive {
                var last = renderer.flush()
                last.isLast = true
                _ = emit(last)
            }
        }
    }

    private init(resources: MarkdownResources) { self.resources = resources }

    private mutating func flush() -> MarkdownSegment {
        let text = NSMutableAttributedString(string: string)
        text.beginEditing()
        for run in runs { text.setAttributes(run.attributes, range: run.range) }
        for paragraph in paragraphs { text.addAttribute(.paragraphStyle, value: paragraph.style, range: paragraph.range) }
        text.endEditing()
        let segment = MarkdownSegment(text: text, anchors: anchors)
        string = ""
        length = 0
        runs = []
        paragraphs = []
        anchors = []
        return segment
    }

    // MARK: 遍历

    private mutating func enter(_ node: CMark.Node) {
        // 图片说明已单独取出。
        if isInsideImage(node) { return }
        switch cmark_node_get_type(node) {
        case CMARK_NODE_BLOCK_QUOTE:
            quoteDepth += 1
            if quoteDepth <= Self.deepest { quotes.append(quoteBlock()) }
        case CMARK_NODE_LIST:
            lists.append(List(isOrdered: cmark_node_get_list_type(node) == CMARK_ORDERED_LIST,
                              number: Int(cmark_node_get_list_start(node)), isTight: cmark_node_get_list_tight(node) != 0))
        case CMARK_NODE_ITEM: beginItem(node)
        case CMARK_NODE_HEADING:
            headingLevel = Int(cmark_node_get_heading_level(node))
            beginParagraph()
        case CMARK_NODE_PARAGRAPH: beginParagraph()
        case CMARK_NODE_HTML_BLOCK: html(node)
        case CMARK_NODE_THEMATIC_BREAK: rule(node)
        case CMARK_NODE_TEXT: append(CMark.literal(node))
        case CMARK_NODE_CODE: append(CMark.literal(node), code: true)
        case CMARK_NODE_HTML_INLINE:
            let tag = CMark.literal(node)
            if tag.range(of: "^<br\\s*/?>$", options: [.regularExpression, .caseInsensitive]) != nil { append("\u{2028}") }
            else if !tag.hasPrefix("<!--") { append(tag, code: true, muted: true) }
        case CMARK_NODE_SOFTBREAK: needsSoftBreak = true
        case CMARK_NODE_LINEBREAK: append("\u{2028}")
        case CMARK_NODE_STRONG: bold += 1
        case CMARK_NODE_EMPH: italic += 1
        case CMARK_NODE_LINK: links.append(cmark_node_get_url(node).map { String(cString: $0) } ?? "")
        case CMARK_NODE_IMAGE: image(node)
        default:
            // 扩展语法的类型在运行时登记，只能按名称区分。
            switch String(cString: cmark_node_get_type_string(node)) {
            case "strikethrough": strike += 1
            case "tasklist": beginItem(node)
            case "table": beginTable(node)
            case "table_header": beginRow(isHeader: true)
            case "table_row": beginRow(isHeader: false)
            case "table_cell": beginParagraph()
            default: break
            }
        }
    }

    private mutating func exit(_ node: CMark.Node) {
        if isInsideImage(node) { return }
        switch cmark_node_get_type(node) {
        case CMARK_NODE_BLOCK_QUOTE:
            if quoteDepth <= Self.deepest { quotes.removeLast() }
            quoteDepth -= 1
        case CMARK_NODE_LIST: lists.removeLast()
        case CMARK_NODE_ITEM: endItem(node)
        case CMARK_NODE_HEADING:
            endParagraph(node, before: headingLevel <= 2 ? 22 : 16, after: 8)
            headingLevel = 0
        case CMARK_NODE_PARAGRAPH:
            endParagraph(node, after: lists.last?.isTight == true ? 3 : 10)
        case CMARK_NODE_STRONG: bold -= 1
        case CMARK_NODE_EMPH: italic -= 1
        case CMARK_NODE_LINK: links.removeLast()
        default:
            switch String(cString: cmark_node_get_type_string(node)) {
            case "strikethrough": strike -= 1
            case "tasklist": endItem(node)
            case "table":
                table = nil
                // 相邻的表格会连在一起，用一个矮行隔开。
                spacer(line: lines(node).1)
            case "table_header", "table_row": tableRow += 1
            case "table_cell": endCell(node)
            default: break
            }
        }
    }

    private func isInsideImage(_ node: CMark.Node) -> Bool {
        guard let parent = cmark_node_parent(node) else { return false }
        return cmark_node_get_type(parent) == CMARK_NODE_IMAGE || (imageDepth(parent))
    }

    /// 图片说明内还可能有强调等嵌套。行内节点很少嵌套，查到块级节点即停。
    private func imageDepth(_ node: CMark.Node) -> Bool {
        var current: CMark.Node? = node, steps = 0
        while let node = current, cmark_node_get_type(node).rawValue & UInt32(CMARK_NODE_TYPE_INLINE) == UInt32(CMARK_NODE_TYPE_INLINE), steps < 64 {
            if cmark_node_get_type(node) == CMARK_NODE_IMAGE { return true }
            current = cmark_node_parent(node)
            steps += 1
        }
        return false
    }

    private func lines(_ node: CMark.Node) -> (Int, Int) {
        let start = max(1, Int(cmark_node_get_start_line(node)))
        return (start, max(start, Int(cmark_node_get_end_line(node))))
    }

    // MARK: 行内内容

    private mutating func append(_ text: String, code: Bool = false, muted: Bool = false) {
        guard !text.isEmpty else { return }
        if needsSoftBreak {
            needsSoftBreak = false
            // 中文段落在源码中折行时，不应多出空格。
            if let before = string.unicodeScalars.last, let after = text.unicodeScalars.first, !(Self.isWide(before) && Self.isWide(after)) {
                write(" ", attributes(Style(size: size, link: links.last)))
            }
        }
        write(text, attributes(Style(bold: bold > 0 || headingLevel > 0 || isHeaderRow, italic: italic > 0, strike: strike > 0,
                                     code: code, muted: muted, size: size, link: links.last)))
    }

    private var size: CGFloat { headingLevel > 0 ? Self.headingSizes[headingLevel - 1] : table == nil ? Self.bodySize : 13 }

    private mutating func write(_ text: String, _ attributes: [NSAttributedString.Key: Any]) {
        let count = text.utf16.count
        string += text
        runs.append((NSRange(location: length, length: count), attributes))
        length += count
    }

    private static func isWide(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2E80...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFF60, 0x20000...0x3FFFF: true
        default: false
        }
    }

    private mutating func attributes(_ style: Style) -> [NSAttributedString.Key: Any] {
        if let known = styles[style] { return known }
        var font = style.code ? NSFont.monospacedSystemFont(ofSize: style.size * 0.9, weight: style.bold ? .semibold : .regular)
            : NSFont.systemFont(ofSize: style.size, weight: style.bold ? .semibold : .regular)
        if style.italic {
            font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic)), size: font.pointSize) ?? font
        }
        var result: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: style.muted ? NSColor.secondaryLabelColor : NSColor.labelColor]
        if style.code, !style.muted { result[.backgroundColor] = NSColor.quaternarySystemFill }
        if style.strike { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link = style.link, !link.isEmpty {
            result[.link] = link
            result[.toolTip] = String(link.prefix(500))
            // 每个链接地址不同，缓存只会增加内存。
            return result
        }
        styles[style] = result
        return result
    }

    private mutating func image(_ node: CMark.Node) {
        let url = cmark_node_get_url(node).map { String(cString: $0) } ?? ""
        let alt = CMark.plainText(node), name = alt.isEmpty ? (url as NSString).lastPathComponent : alt
        func note(_ text: String, link: String?) {
            var style = Style(muted: true, size: size)
            style.link = links.last ?? link
            append("") // 先处理折行
            write("〔\(text)：\(name)〕", attributes(style))
        }
        if needsSoftBreak { needsSoftBreak = false; write(" ", attributes(Style(size: size))) }
        switch resources.target(url) {
        case .web: note("远程图片未加载", link: url)
        case let .file(path, _, isInside):
            guard isInside || resources.allowed.contains(path) else { return note("图片在项目之外，点按显示", link: url) }
            let found: ReaderImage?
            if let known = images[path] { found = known } else {
                found = ReaderImage(path: path)
                images[path] = found
            }
            guard let found else {
                return note(FileManager.default.fileExists(atPath: path) ? "图片无法显示" : "找不到图片", link: nil)
            }
            var attributes: [NSAttributedString.Key: Any] = [.attachment: found, .font: NSFont.systemFont(ofSize: size)]
            if !alt.isEmpty { attributes[.toolTip] = alt }
            if let link = links.last, !link.isEmpty { attributes[.link] = link }
            write("\u{FFFC}", attributes)
        case .anchor, .unsupported: note("图片地址无效", link: nil)
        }
    }

    // MARK: 段落

    private var depth: Int { min(lists.count, Self.deepest) }

    private mutating func beginParagraph() {
        needsSoftBreak = false
        paragraphStart = length
        if table == nil { takeMarker() }
    }

    private mutating func takeMarker() {
        guard let marker else { return }
        self.marker = nil
        write(marker + "\t", attributes(Style(size: Self.bodySize)))
    }

    private func style(before: CGFloat = 0, after: CGFloat = 0, spacing: CGFloat = 4) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = spacing
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        style.textBlocks = quotes
        let indent = CGFloat(depth) * Self.indent
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        return style
    }

    private mutating func endParagraph(_ node: CMark.Node, before: CGFloat = 0, after: CGFloat) {
        needsSoftBreak = false
        let style = style(before: before, after: after, spacing: headingLevel > 0 ? 2 : 4)
        // 带项目符号的首行向左伸出。
        if let first = runs.last(where: { $0.range.location == paragraphStart }), depth > 0,
           (string as NSString).substring(with: first.range).hasSuffix("\t") {
            style.firstLineHeadIndent = max(0, style.headIndent - Self.indent + 4)
            style.tabStops = [NSTextTab(textAlignment: .left, location: style.headIndent)]
        }
        let (line, end) = lines(node)
        finish(style, line: line, endLine: end)
    }

    private mutating func finish(_ style: NSParagraphStyle, line: Int, endLine: Int) {
        // 换行符的字号会撑高所在行，沿用段内文字的字体。
        write("\n", [.font: runs.last?.attributes[.font] ?? NSFont.systemFont(ofSize: Self.bodySize)])
        let range = NSRange(location: paragraphStart, length: length - paragraphStart)
        paragraphs.append((range, style))
        anchors.append(.init(location: range.location, length: range.length, line: line, endLine: endLine))
        paragraphStart = length
    }

    private mutating func spacer(line: Int) {
        paragraphStart = length
        write("\u{200B}", [.font: NSFont.systemFont(ofSize: 4)])
        finish(style(spacing: 2), line: line, endLine: line)
    }

    private mutating func beginItem(_ node: CMark.Node) {
        guard !lists.isEmpty else { return }
        if marker != nil { emptyItem(node) }
        let list = lists[lists.count - 1]
        if String(cString: cmark_node_get_type_string(node)) == "tasklist" {
            marker = cmark_gfm_extensions_get_tasklist_item_checked(node) ? "☑" : "☐"
        } else {
            marker = list.isOrdered ? "\(list.number)." : ["•", "◦", "▪"][(lists.count - 1) % 3]
        }
        lists[lists.count - 1].number += 1
    }

    private mutating func endItem(_ node: CMark.Node) { if marker != nil { emptyItem(node) } }

    /// 条目为空，或首个内容不是文字。
    private mutating func emptyItem(_ node: CMark.Node) {
        beginParagraph()
        endParagraph(node, after: 3)
    }

    /// NSTextBlock 会强制排完整块。长代码改用等宽段落，按真实 LF 建锚点，
    /// 每批只交付一小段，不在文本中插入换行或省略符。
    private mutating func longCode(_ text: String, node: CMark.Node, emit: (MarkdownSegment) -> Bool) -> Bool {
        let (first, end) = lines(node)
        if marker != nil { beginParagraph(); finish(style(), line: first, endLine: first) }
        if length > 0 && !emit(flush()) { return false }
        var fence: Int32 = 0, offset: Int32 = 0, character: CChar = 0
        let fenced = cmark_node_get_fenced(node, &fence, &offset, &character) != 0
        var line = first + (fenced ? 1 : 0)
        let paragraph = NSMutableParagraphStyle()
        paragraph.headIndent = CGFloat(depth + quotes.count) * Self.indent + 10
        paragraph.firstLineHeadIndent = paragraph.headIndent
        paragraph.lineSpacing = 2
        paragraph.defaultTabInterval = 30
        paragraph.tabStops = []
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular),
            .foregroundColor: NSColor.labelColor, .backgroundColor: NSColor.quaternarySystemFill,
            .paragraphStyle: paragraph,
        ]
        let source = text as NSString
        var start = 0, cursor = 0
        while cursor < source.length {
            if Task.isCancelled { return false }
            let newline = source.range(of: "\n", options: .literal, range: NSRange(location: cursor, length: source.length - cursor))
            let next = newline.location == NSNotFound ? source.length : NSMaxRange(newline)
            anchors.append(.init(location: cursor - start, length: next - cursor, line: min(line, end), endLine: min(line, end)))
            line += 1
            cursor = next
            if cursor - start >= 12_288 || cursor == source.length {
                let part = source.substring(with: NSRange(location: start, length: cursor - start))
                let segment = MarkdownSegment(text: NSAttributedString(string: part, attributes: attributes), anchors: anchors)
                guard emit(segment) else { return false }
                anchors = []
                start = cursor
            }
        }
        spacer(line: end)
        return true
    }

    private mutating func code(_ text: String, line: Int, endLine: Int, muted: Bool = false) {
        if marker != nil {
            beginParagraph()
            finish(style(), line: line, endLine: line)
        }
        let block = Self.block()
        block.backgroundColor = muted ? nil : .quaternarySystemFill
        if !muted { block.setWidth(10, type: .absoluteValueType, for: .padding) }
        block.setWidth(CGFloat(depth) * Self.indent, type: .absoluteValueType, for: .margin, edge: .minX)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        style.textBlocks = quotes + [block]
        style.defaultTabInterval = 30
        style.tabStops = []
        let content = text.hasSuffix("\n") ? String(text.dropLast()) : text
        paragraphStart = length
        write(content, [
            .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular),
            .foregroundColor: muted ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ])
        finish(style, line: line, endLine: endLine)
        // 文本块的下边距会被涂上底色，因此另加一个矮行。
        spacer(line: endLine)
    }

    private mutating func html(_ node: CMark.Node) {
        let text = CMark.literal(node), trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<!--"), trimmed.hasSuffix("-->"), trimmed.components(separatedBy: "-->").count == 2 { return }
        let (line, end) = lines(node)
        code(text, line: line, endLine: end, muted: true)
    }

    private mutating func rule(_ node: CMark.Node) {
        let block = Self.block()
        block.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
        block.setBorderColor(.separatorColor)
        block.setWidth(10, type: .absoluteValueType, for: .margin, edge: .minY)
        let style = NSMutableParagraphStyle()
        style.textBlocks = quotes + [block]
        paragraphStart = length
        write("\u{200B}", [.font: NSFont.systemFont(ofSize: 6)])
        finish(style, line: lines(node).0, endLine: lines(node).1)
    }

    /// 不指定宽度时，文本块会缩到最窄。
    private static func block() -> NSTextBlock {
        let block = NSTextBlock()
        block.setValue(100, type: .percentageValueType, for: .width)
        return block
    }

    private func quoteBlock() -> NSTextBlock {
        let block = Self.block()
        block.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
        block.setBorderColor(.tertiaryLabelColor)
        block.setWidth(12, type: .absoluteValueType, for: .padding, edge: .minX)
        block.setWidth(CGFloat(depth) * Self.indent, type: .absoluteValueType, for: .margin, edge: .minX)
        block.setWidth(8, type: .absoluteValueType, for: .margin, edge: .maxY)
        return block
    }

    // MARK: 表格

    private mutating func beginTable(_ node: CMark.Node) {
        if marker != nil { emptyItem(node) }
        tableColumns = Int(cmark_gfm_extensions_get_table_columns(node))
        let raw = cmark_gfm_extensions_get_table_alignments(node)
        alignments = (0..<tableColumns).map { index in
            switch raw?[index] {
            case UInt8(ascii: "c"): .center
            case UInt8(ascii: "r"): .right
            default: .natural
            }
        }
        var rows = 0, child = cmark_node_first_child(node)
        while let row = child, rows <= Self.tableRows { rows += 1; child = cmark_node_next(row) }
        isLargeTable = rows > Self.tableRows
        tableRow = 0
        table = makeTable()
    }

    private func makeTable() -> NSTextTable {
        let table = NSTextTable()
        table.numberOfColumns = max(1, tableColumns)
        table.layoutAlgorithm = isLargeTable ? .fixedLayoutAlgorithm : .automaticLayoutAlgorithm
        table.collapsesBorders = true
        table.hidesEmptyCells = false
        return table
    }

    private mutating func beginRow(isHeader: Bool) {
        isHeaderRow = isHeader
        tableColumn = 0
        if tableRow == Self.tableRows {
            table = makeTable()
            tableRow = 0
        }
    }

    private mutating func endCell(_ node: CMark.Node) {
        needsSoftBreak = false
        guard let table, tableColumn < tableColumns else { return }
        let block = NSTextTableBlock(table: table, startingRow: tableRow, rowSpan: 1, startingColumn: tableColumn, columnSpan: 1)
        block.setWidth(1, type: .absoluteValueType, for: .border)
        block.setBorderColor(.separatorColor)
        block.setWidth(6, type: .absoluteValueType, for: .padding)
        if isLargeTable { block.setContentWidth(100 / CGFloat(tableColumns), type: .percentageValueType) }
        if isHeaderRow { block.backgroundColor = .quaternarySystemFill }
        let style = NSMutableParagraphStyle()
        style.alignment = alignments[tableColumn]
        style.lineSpacing = 2
        style.textBlocks = quotes + [block]
        let line = lines(cmark_node_parent(node) ?? node).0
        finish(style, line: line, endLine: line)
        tableColumn += 1
    }
}
