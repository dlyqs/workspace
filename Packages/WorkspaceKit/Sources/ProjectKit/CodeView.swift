import AppKit
import GitKit
import ReaderKit
import SwiftUI

/// 供只读显示的文本，在后台生成。
final class CodeContent: Sendable {
    let text: String
    let lineCount: Int
    /// 差异才有。文件阅读只显示连续行号。
    let diff: [GitDiff.Line]?
    enum Column { case old, new }
    let firstAddition: GitDiff.Line?
    let firstRemoval: GitDiff.Line?
    let layout: DiffLayout?
    let column: Column?
    let highlights: [Int: [NSRange]]
    let secondary: [NSRange]
    let digits: Int

    private static let longestLine = 5000
    let focusedRange: NSRange?

    init(file text: String, focus: TextHit? = nil) {
        diff = nil
        firstAddition = nil
        firstRemoval = nil
        column = nil
        layout = nil
        highlights = [:]
        secondary = []
        if let count = Self.plainLineCount(text) {
            focusedRange = focus.map { NSRange(location: $0.absoluteOffset, length: $0.match.utf16.count) }
            self.text = text
            lineCount = count
            digits = String(count).count
            return
        }
        // 按字节切分。Swift 把 \r\n 视为一个字符，按字符切分会漏掉 Windows 换行。
        var shown = "", target: NSRange?, number = 0
        shown.reserveCapacity(text.utf8.count)
        for bytes in text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false) {
            if number > 0 { shown.append("\n") }
            number += 1
            var row = String(decoding: bytes, as: UTF8.self)
            if let focus, focus.line == number {
                var column = focus.offset
                // 超长行只在本次定位时改为显示命中附近，避免截掉所查文字或让原生文本系统排版整行。
                if column + focus.match.utf16.count > Self.longestLine {
                    row = focus.before + focus.match + focus.after
                    column = focus.before.utf16.count
                }
                target = NSRange(location: shown.utf16.count + column, length: focus.match.utf16.count)
            }
            shown += Self.clean(row)
        }
        focusedRange = target
        self.text = shown
        lineCount = number
        digits = String(number).count
    }

    init(diff: GitDiff, column: Column? = nil, highlights: [Int: [NSRange]] = [:]) {
        focusedRange = nil
        self.column = column
        let layout = column == nil ? DiffLayout(diff) : nil
        self.layout = layout
        let marks = layout?.highlights ?? highlights
        var shown = "", secondary = [NSRange](), ranges = [Int: [NSRange]](), offset = 0, largest = 1
        for (index, line) in diff.lines.enumerated() {
            let value = Self.clean(line.text)
            let length = value.utf16.count
            if index > 0 { shown.append("\n") }
            shown += value
            if line.kind == .hunk || line.kind == .note {
                secondary.append(NSRange(location: offset, length: length))
            } else if let local = marks[index], value == line.text {
                ranges[index] = local.map { NSRange(location: offset + $0.location, length: $0.length) }
            }
            offset += length + 1
            largest = max(largest, line.old ?? 0, line.new ?? 0)
        }
        self.highlights = ranges
        self.secondary = secondary
        text = shown
        lineCount = diff.lines.count
        self.diff = diff.lines
        firstAddition = diff.lines.first { $0.kind == .added && $0.new != nil }
        firstRemoval = diff.lines.first { $0.kind == .removed && $0.old != nil }
        digits = String(largest).count
    }

    /// 差异可能在点击之前已经过期。仅在后台核对目标行，避免在主线程遍历长文件。
    func matches(_ line: GitDiff.Line) -> Bool {
        guard let number = line.new, number > 0, number <= lineCount else { return false }
        var rest = text.utf8[...]
        for _ in 1..<number {
            guard let end = rest.firstIndex(of: 10) else { return false }
            rest = rest[rest.index(after: end)...]
        }
        let expected = line.text.hasSuffix("␍") ? String(line.text.dropLast()) : line.text
        return rest.prefix(while: { $0 != 10 }).elementsEqual(Self.clean(expected).utf8)
    }

    /// 多数文件无需替换任何字符。先整体扫描一遍，避免为每行分配字符串。需要替换时返回 nil。
    private static func plainLineCount(_ text: String) -> Int? {
        var text = text
        return text.withUTF8 { bytes in
            var lines = 1, start = 0
            for index in bytes.indices {
                switch bytes[index] {
                case 0x0A:
                    if index - start > longestLine { return nil }
                    lines += 1
                    start = index + 1
                case 0x0B, 0x0C, 0x0D: return nil
                case 0xC2 where index + 1 < bytes.count && bytes[index + 1] == 0x85: return nil
                case 0xE2 where index + 2 < bytes.count && bytes[index + 1] == 0x80 && (bytes[index + 2] == 0xA8 || bytes[index + 2] == 0xA9): return nil
                default: break
                }
            }
            return bytes.count - start > longestLine ? nil : lines
        }
    }

    /// 除换行外，其他会被文本系统当作换行的字符都要替换，否则行号会错位。
    private static func clean(_ line: String) -> String {
        var line = line
        if line.utf8.last == 0x0D { line = String(decoding: line.utf8.dropLast(), as: UTF8.self) }
        let breaks: Set<Unicode.Scalar> = ["\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"]
        if line.unicodeScalars.contains(where: breaks.contains) {
            line = String(String.UnicodeScalarView(line.unicodeScalars.map { breaks.contains($0) ? "␤" : $0 }))
        }
        if line.utf8.count > longestLine, line.count > longestLine { line = String(line.prefix(longestLine)) + " …（此行过长，未全部显示）" }
        return line
    }
}

/// 不换行的等宽文本。行高固定，因此行号和底色按行直接定位，无需完整排版。
struct CodeView: NSViewRepresentable {
    let content: CodeContent
    /// 标识相同时保留滚动位置，例如文件被外部修改后刷新。
    let identity: String

    var jump: FileViewerModel.Jump?
    var onScroll: ((Double) -> Void)?
    var onOpenLine: ((GitDiff.Line) -> Void)?

    func makeNSView(context: Context) -> CodeContainer { CodeContainer() }
    func updateNSView(_ view: CodeContainer, context: Context) {
        view.onScroll = onScroll
        view.onOpenLine = onOpenLine
        view.show(content, identity: identity)
        view.follow(jump)
    }
}

final class CodeContainer: NSView {
    static let lineHeight: CGFloat = 17
    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    let textView: CodeTextView
    private let scroll = NSScrollView()
    private let gutter = CodeGutter()
    private var content: CodeContent?
    private var identity: String?
    /// 用户滚动后顶部对应的行，从 1 开始。
    var onScroll: ((Double) -> Void)?
    var onOpenLine: ((GitDiff.Line) -> Void)? {
        didSet {
            gutter.onOpenLine = onOpenLine
            textView.onOpenLine = onOpenLine
        }
    }
    private var isScrolling = false
    private var lastJump: UUID?
    private var pendingJump: FileViewerModel.Jump?
    private var lastBounds: NSRect = .zero
    private var attaching = false
    private var savedOrigin = NSPoint.zero

    // SwiftUI 可能先排版再挂载。AppKit 更换 backing 时会在两次回调之间把 clip view 的原点重置。
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        savedOrigin = scroll.contentView.bounds.origin
        attaching = true
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { attaching = false; return }
        // 视图挂载回调结束后 SwiftUI 仍会重置 clip view。等本轮挂载结束再恢复位置。
        Task { @MainActor [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            scroll.contentView.scroll(to: savedOrigin)
            scroll.reflectScrolledClipView(scroll.contentView)
            attaching = false
        }
    }

    func follow(_ jump: FileViewerModel.Jump?) {
        guard let jump, lastJump != jump.id else { return }
        pendingJump = jump
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func highlight(_ line: Int) {
        textView.highlightedLine = line
        if let range = content?.focusedRange, NSMaxRange(range) <= textView.string.utf16.count {
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
            savedOrigin.x = scroll.contentView.bounds.minX
        }
        let token = UUID()
        textView.highlightToken = token
        Task { [weak textView] in
            try? await Task.sleep(for: .seconds(1.5))
            if textView?.highlightToken == token { textView?.highlightedLine = nil }
        }
    }

    init() {
        let storage = NSTextStorage(), layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 6
        // 只排版可见部分，大文件可立即显示。
        layout.allowsNonContiguousLayout = true
        layout.usesFontLeading = false
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        textView = CodeTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainerInset = .zero
        textView.drawsBackground = false
        textView.setAccessibilityLabel("内容")
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        scroll.contentView.postsBoundsChangedNotifications = true
        addSubview(scroll)
        addSubview(gutter)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        // 尺寸变化引起的位置修正不是用户滚动。
        let wasScrolling = isScrolling
        isScrolling = true
        defer { isScrolling = wasScrolling }
        let width = gutter.width(for: content)
        gutter.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        scroll.frame = NSRect(x: width, y: 0, width: max(0, bounds.width - width), height: bounds.height)
        // 行高固定，总高度可直接得出。否则未排版的大文件会先按较小的高度限制滚动位置。
        let height = CGFloat(content?.lineCount ?? 0) * Self.lineHeight
        textView.minSize = NSSize(width: scroll.contentSize.width, height: max(scroll.contentSize.height, height))
        if textView.frame.height < textView.minSize.height { textView.setFrameSize(NSSize(width: textView.frame.width, height: textView.minSize.height)) }
        if let jump = pendingJump, bounds.height > 0, bounds.width > 0 {
            pendingJump = nil
            lastJump = jump.id
            let y = min(max(0, CGFloat(jump.line - 1) * Self.lineHeight), max(0, height - scroll.contentSize.height))
            savedOrigin = NSPoint(x: 0, y: y)
            scroll.contentView.scroll(to: savedOrigin)
            scroll.reflectScrolledClipView(scroll.contentView)
            if jump.highlight { highlight(jump.line) }
        }
    }

    @objc private func scrolled() {
        let previous = lastBounds
        lastBounds = scroll.contentView.bounds
        gutter.offset = lastBounds.minY
        gutter.needsDisplay = true
        guard !attaching, !isScrolling, pendingJump == nil, previous.minY != lastBounds.minY,
              previous.size == lastBounds.size, !isHiddenOrHasHiddenAncestor else { return }
        onScroll?(topLine)
    }

    var topLine: Double { max(0, scroll.contentView.bounds.minY) / Self.lineHeight + 1 }

    func scroll(toLine line: Double) {
        guard let content else { return }
        layoutSubtreeIfNeeded()
        let wasScrolling = isScrolling
        isScrolling = true
        defer { isScrolling = wasScrolling }
        let limit = max(0, CGFloat(content.lineCount) * Self.lineHeight - scroll.contentSize.height)
        savedOrigin = NSPoint(x: scroll.contentView.bounds.minX, y: min(max(0, (line - 1) * Self.lineHeight), limit))
        scroll.contentView.scroll(to: savedOrigin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func show(_ content: CodeContent, identity: String) {
        guard content !== self.content else { return }
        let isSame = identity == self.identity, origin = isSame ? scroll.contentView.bounds.origin : .zero
        let selection = SelectionKeeper(textView)
        let wasScrolling = isScrolling
        isScrolling = true
        defer { isScrolling = wasScrolling }
        self.content = content
        self.identity = identity
        textView.highlightedLine = nil
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = Self.lineHeight
        style.maximumLineHeight = Self.lineHeight
        style.lineBreakMode = .byClipping
        style.tabStops = []
        style.defaultTabInterval = Self.font.maximumAdvancement.width * 4
        textView.textStorage?.setAttributedString(NSAttributedString(string: content.text, attributes: [
            .font: Self.font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style, .baselineOffset: 2,
        ]))
        textView.highlights = content.highlights
        if let storage = textView.textStorage, !content.secondary.isEmpty {
            storage.beginEditing()
            for range in content.secondary {
                storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
            }
            storage.endEditing()
        }
        if isSame { selection.restore() } else { textView.setSelectedRange(NSRange(location: 0, length: 0)) }
        textView.lines = content.diff
        gutter.content = content
        needsLayout = true
        layoutSubtreeIfNeeded()
        textView.scroll(origin)
        scrolled()
    }
}

final class CodeTextView: NSTextView {
    var highlightedLine: Int? { didSet { needsDisplay = true } }
    var highlightToken: UUID?
    var highlights = [Int: [NSRange]]()
    var lines: [GitDiff.Line]? { didSet { needsDisplay = true } }
    var onOpenLine: ((GitDiff.Line) -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? {
        // AppKit 构建查词菜单时可能改变选择和视口，先保存按下时的文档坐标。
        let y = convert(event.locationInWindow, from: nil).y
        let row = Int(y / CodeContainer.lineHeight)
        let menu = super.menu(for: event)
        guard let lines, lines.indices.contains(row), onOpenLine != nil, let number = lines[row].new ?? lines[row].old else { return menu }
        let result = menu?.copy() as? NSMenu ?? NSMenu()
        let item = NSMenuItem(title: "在文件中查看第 \(number) 行", action: #selector(openLine(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = (row, lines[row])
        result.insertItem(.separator(), at: 0)
        result.insertItem(item, at: 0)
        return result
    }

    @objc private func openLine(_ sender: NSMenuItem) {
        if let (index, line) = sender.representedObject as? (Int, GitDiff.Line),
           let lines, lines.indices.contains(index), lines[index] == line { onOpenLine?(line) }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        if let line = highlightedLine {
            NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
            NSRect(x: rect.minX, y: CGFloat(line - 1) * CodeContainer.lineHeight, width: rect.width, height: CodeContainer.lineHeight).fill(using: .sourceOver)
        }
        guard let lines, !lines.isEmpty else { return }
        let height = CodeContainer.lineHeight
        for index in max(0, Int(rect.minY / height))...max(0, Int(rect.maxY / height)) where index < lines.count {
            guard let color = CodeGutter.background(lines[index].kind) else { continue }
            color.setFill()
            NSRect(x: rect.minX, y: CGFloat(index) * height, width: rect.width, height: height).fill(using: .sourceOver)
            // 只请求可见行的字形矩形，制表符和宽字符也由文本系统排版。
            guard let spans = highlights[index], let layoutManager, let textContainer else { continue }
            color.withAlphaComponent(0.31).setFill()
            for span in spans {
                let glyphs = layoutManager.glyphRange(forCharacterRange: span, actualCharacterRange: nil)
                let box = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                NSRect(x: textContainerOrigin.x + box.minX, y: CGFloat(index) * height,
                       width: box.width, height: height).fill(using: .sourceOver)
            }
        }
    }
}

/// 行号栏。差异同时显示新旧行号和加减号，不只依赖颜色。
final class CodeGutter: NSView {
    var content: CodeContent? { didSet { needsDisplay = true } }
    var offset: CGFloat = 0
    var onOpenLine: ((GitDiff.Line) -> Void)? {
        didSet { toolTip = onOpenLine == nil ? nil : "点行号查看该版本的源码" }
    }

    func target(at point: NSPoint) -> GitDiff.Line? {
        guard let content, let lines = content.diff, point.y >= 0, point.x >= 0 else { return nil }
        let row = Int((point.y + offset) / CodeContainer.lineHeight)
        guard lines.indices.contains(row) else { return nil }
        var line = lines[row]
        let width = columnWidth(content)
        guard point.x < (content.column == nil ? 2 : 1) * width else { return nil }
        if content.column == .old || (content.column == nil && point.x < width) {
            line.new = nil
        } else { line.old = nil }
        return line.new == nil && line.old == nil ? nil : line
    }

    override func mouseDown(with event: NSEvent) {
        if let line = target(at: convert(event.locationInWindow, from: nil)) { onOpenLine?(line) }
    }

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)

    override var isFlipped: Bool { true }

    static func background(_ kind: GitDiff.LineKind) -> NSColor? {
        switch kind {
        case .added: .systemGreen.withAlphaComponent(0.16)
        case .removed: .systemRed.withAlphaComponent(0.16)
        case .hunk: .systemBlue.withAlphaComponent(0.08)
        default: nil
        }
    }

    private func columnWidth(_ content: CodeContent) -> CGFloat { CGFloat(max(2, content.digits)) * 8 + 8 }

    func width(for content: CodeContent?) -> CGFloat {
        guard let content else { return 0 }
        return content.diff == nil ? columnWidth(content) + 4 : columnWidth(content) * (content.column == nil ? 2 : 1) + 16
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        guard let content else { return }
        let height = CodeContainer.lineHeight, column = columnWidth(content)
        let first = max(0, Int(offset / height)), last = min(content.lineCount, Int((offset + bounds.height) / height) + 1)
        guard first < last else { return }
        func draw(_ text: String, right: CGFloat, y: CGFloat, color: NSColor = .labelColor) {
            let string = NSAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: color])
            string.draw(at: NSPoint(x: right - string.size().width, y: y + 2))
        }
        for index in first..<last {
            let y = CGFloat(index) * height - offset
            guard let line = content.diff?[index] else {
                draw(String(index + 1), right: column - 2, y: y)
                continue
            }
            if let color = Self.background(line.kind) {
                color.setFill()
                NSRect(x: 0, y: y, width: bounds.width, height: height).fill(using: .sourceOver)
            }
            let right = content.column == nil ? column * 2 : column
            if let old = line.old { draw(String(old), right: column - 2, y: y) }
            if let new = line.new { draw(String(new), right: right - 2, y: y) }
            if line.kind == .added { draw("+", right: right + 12, y: y, color: .labelColor) }
            if line.kind == .removed { draw("−", right: right + 12, y: y, color: .labelColor) }
        }
    }
}
