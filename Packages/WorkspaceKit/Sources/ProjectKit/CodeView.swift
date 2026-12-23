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
    let digits: Int

    private static let longestLine = 5000

    init(file text: String) {
        diff = nil
        if let count = Self.plainLineCount(text) {
            self.text = text
            lineCount = count
            digits = String(count).count
            return
        }
        // 按字节切分。Swift 把 \r\n 视为一个字符，按字符切分会漏掉 Windows 换行。
        let lines = text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false).map { Self.clean(String(decoding: $0, as: UTF8.self)) }
        self.text = lines.joined(separator: "\n")
        lineCount = lines.count
        digits = String(max(1, lines.count)).count
    }

    init(diff: GitDiff) {
        text = diff.lines.map { Self.clean($0.text) }.joined(separator: "\n")
        lineCount = diff.lines.count
        self.diff = diff.lines
        digits = String(max(1, diff.lines.map { max($0.old ?? 0, $0.new ?? 0) }.max() ?? 1)).count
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

    func makeNSView(context: Context) -> CodeContainer { CodeContainer() }
    func updateNSView(_ view: CodeContainer, context: Context) { view.show(content, identity: identity) }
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
    private var isScrolling = false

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
    }

    @objc private func scrolled() {
        gutter.offset = scroll.contentView.bounds.minY
        gutter.needsDisplay = true
        if !isScrolling { onScroll?(topLine) }
    }

    var topLine: Double { max(0, scroll.contentView.bounds.minY) / Self.lineHeight + 1 }

    func scroll(toLine line: Double) {
        guard let content else { return }
        layoutSubtreeIfNeeded()
        let wasScrolling = isScrolling
        isScrolling = true
        defer { isScrolling = wasScrolling }
        let limit = max(0, CGFloat(content.lineCount) * Self.lineHeight - scroll.contentSize.height)
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: min(max(0, (line - 1) * Self.lineHeight), limit)))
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
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = Self.lineHeight
        style.maximumLineHeight = Self.lineHeight
        style.lineBreakMode = .byClipping
        style.tabStops = []
        style.defaultTabInterval = Self.font.maximumAdvancement.width * 4
        textView.textStorage?.setAttributedString(NSAttributedString(string: content.text, attributes: [
            .font: Self.font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style, .baselineOffset: 2,
        ]))
        if let lines = content.diff {
            // 区块标题与说明弱化显示。
            var location = 0
            for (index, text) in content.text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false).enumerated() {
                let length = String(decoding: text, as: UTF8.self).utf16.count
                if index < lines.count, lines[index].kind == .hunk || lines[index].kind == .note {
                    textView.textStorage?.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: location, length: length))
                }
                location += length + 1
            }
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
    var lines: [GitDiff.Line]? { didSet { needsDisplay = true } }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let lines, !lines.isEmpty else { return }
        let height = CodeContainer.lineHeight
        for index in max(0, Int(rect.minY / height))...max(0, Int(rect.maxY / height)) where index < lines.count {
            guard let color = CodeGutter.background(lines[index].kind) else { continue }
            color.setFill()
            NSRect(x: rect.minX, y: CGFloat(index) * height, width: rect.width, height: height).fill(using: .sourceOver)
        }
    }
}

/// 行号栏。差异同时显示新旧行号和加减号，不只依赖颜色。
final class CodeGutter: NSView {
    var content: CodeContent? { didSet { needsDisplay = true } }
    var offset: CGFloat = 0
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)

    override var isFlipped: Bool { true }

    static func background(_ kind: GitDiff.LineKind) -> NSColor? {
        switch kind {
        case .added: .systemGreen.withAlphaComponent(0.16)
        case .removed: .systemRed.withAlphaComponent(0.16)
        case .hunk: .systemBlue.withAlphaComponent(0.08)
        default: nil
        }
    }

    private func columnWidth(_ content: CodeContent) -> CGFloat { CGFloat(max(2, content.digits)) * 7 + 8 }

    func width(for content: CodeContent?) -> CGFloat {
        guard let content else { return 0 }
        return content.diff == nil ? columnWidth(content) + 4 : columnWidth(content) * 2 + 16
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        guard let content else { return }
        let height = CodeContainer.lineHeight, column = columnWidth(content)
        let first = max(0, Int(offset / height)), last = min(content.lineCount, Int((offset + bounds.height) / height) + 1)
        guard first < last else { return }
        func draw(_ text: String, right: CGFloat, y: CGFloat, color: NSColor = .tertiaryLabelColor) {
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
            if let old = line.old { draw(String(old), right: column - 2, y: y) }
            if let new = line.new { draw(String(new), right: column * 2 - 2, y: y) }
            if line.kind == .added { draw("+", right: column * 2 + 12, y: y, color: .systemGreen) }
            if line.kind == .removed { draw("−", right: column * 2 + 12, y: y, color: .systemRed) }
        }
    }
}
