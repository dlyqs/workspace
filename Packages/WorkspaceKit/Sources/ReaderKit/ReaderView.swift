import AppKit

/// 原生排版的阅读视图。内容分段送达，只排版可见部分。
public final class ReaderView: NSView {
    /// 适合中英文混排的行宽。
    private static let readableWidth: CGFloat = 720
    /// 不超过此长度时从头连续排版，位置精确，改变宽度时重排约需 0.1 秒以内。
    /// 更长的文档只排可见部分，跳转位置可能相差几段。
    nonisolated static let exactLength = 128 << 10

    let textView: ReaderTextView
    private let scroll = NSScrollView()
    private var anchors: [MarkdownSegment.Anchor] = []
    private var task: Task<Void, Never>?
    /// 目标位置尚未送达时先记下，用户自行滚动后作废。
    private var pendingLine: Double?
    private var isScrolling = false
    /// 可见区域顶部的字符及其相对偏移。补排上方内容会改变总高度，据此保持画面不动。
    private var pin: (location: Int, offset: CGFloat)?
    private var knownHeight: CGFloat = 0
    private var laidOutWidth: CGFloat = 0
    private var reflow: Task<Void, Never>?
    /// 上次折行耗时较长。
    private var isSlow = false

    /// 首段内容已可显示。
    public private(set) var isReady = false
    public private(set) var isComplete = false
    public var onReady: (() -> Void)?
    /// 用户滚动后顶部对应的源码行。
    public var onScroll: ((Double) -> Void)?
    public var onLink: ((String) -> Void)?

    public init() {
        // 使用 TextKit 1：表格、引用条和代码底色依赖 NSTextTable 与 NSTextBlock，TextKit 2 不支持。
        let storage = NSTextStorage(), layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        textView = ReaderTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.drawsBackground = false
        textView.setAccessibilityLabel("阅读内容")
        textView.onLink = { [weak self] in self?.onLink?($0) }
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = .textBackgroundColor
        scroll.contentView.postsBoundsChangedNotifications = true
        addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(heightChanged), name: NSView.frameDidChangeNotification, object: textView)
        NotificationCenter.default.addObserver(self, selector: #selector(imageLoaded), name: ReaderImageCache.didLoad, object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        // 本视图独占这套 TextKit 对象。最后断开两端，避免空布局随开关次数累积。
        if let layout = textView.layoutManager, let storage = layout.textStorage {
            layout.removeTextContainer(at: 0)
            storage.removeLayoutManager(layout)
        }
    }

    public override var isFlipped: Bool { true }
    public var focusView: NSView { textView }

    public override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let wasScrolling = isScrolling
        isScrolling = true
        scroll.frame = bounds
        isScrolling = wasScrolling
        guard laidOutWidth != bounds.width else { return }
        reflow?.cancel()
        // 拖动时每帧重新折行会掉帧。较慢的文档先保持原样，停下后再折行一次。
        guard laidOutWidth > 0, isSlow, isReady else { return applyWidth() }
        reflow = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            if !Task.isCancelled { self?.applyWidth() }
        }
    }

    /// 按当前宽度重新折行，保持顶部内容不变。
    private func applyWidth() {
        let line = pendingLine ?? topLine, start = ContinuousClock.now
        let wasScrolling = isScrolling
        isScrolling = true
        laidOutWidth = bounds.width
        let size = scroll.contentSize
        textView.textContainerInset = NSSize(width: max(20, (size.width - Self.readableWidth) / 2), height: 20)
        textView.minSize = size
        textView.fixedWidth = size.width
        textView.setFrameSize(NSSize(width: size.width, height: max(size.height, textView.frame.height)))
        isScrolling = wasScrolling
        if let line { scroll(toLine: line) }
        isSlow = textView.layoutManager?.allowsNonContiguousLayout == true || ContinuousClock.now - start > .milliseconds(6)
    }

    func finishReflow() async { await reflow?.value }

    // MARK: 载入

    /// 旧内容保留到 `line` 所在的部分排好后再替换，避免刷新时闪烁或跳动。
    public func load(_ source: MarkdownSource, resources: MarkdownResources, at line: Double) {
        task?.cancel()
        pendingLine = nil
        isComplete = false
        let isExact = source.text.utf8.count <= Self.exactLength
        let (stream, continuation) = AsyncStream.makeStream(of: MarkdownSegment.self)
        let work = Task.detached(priority: .userInitiated) {
            MarkdownRenderer.render(source, resources: resources) { segment in
                continuation.yield(segment)
                return !Task.isCancelled
            }
            continuation.finish()
        }
        task = Task { [weak self] in
            await withTaskCancellationHandler {
                var waiting: [MarkdownSegment] = [], isShown = false
                for await segment in stream {
                    guard let self, !Task.isCancelled else { return }
                    if isShown {
                        self.append([segment])
                        // 逐段追加时让出主线程处理输入。
                        await Task.yield()
                        continue
                    }
                    waiting.append(segment)
                    let target = self.pendingLine ?? line
                    if let last = segment.anchors.last, Double(last.endLine) >= target || (!isExact && !self.isReady) {
                        isShown = true
                        self.replace(waiting, at: target, isExact: isExact)
                        waiting = []
                    }
                }
                guard let self, !Task.isCancelled else { return }
                self.isComplete = true
                if !isShown { self.replace(waiting, at: self.pendingLine ?? line, isExact: isExact) }
                if let pending = self.pendingLine { self.scroll(toLine: pending) }
            } onCancel: { work.cancel() }
        }
    }

    public func cancel() { task?.cancel(); reflow?.cancel() }
    public func finishLoading() async { await task?.value }

    /// 视图拆除时释放正文。仅取消加载或切换模式时仍保留原文和选区。
    public func close() {
        cancel()
        pendingLine = nil
        pin = nil
        anchors = []
        isReady = false
        isComplete = false
        // TextKit 的布局管理器可能在视图消失后继续持有表格和段落属性。
        textView.layoutManager?.backgroundLayoutEnabled = false
        isScrolling = true
        clearStorage()
        isScrolling = false
    }

    private func clearStorage() {
        if let storage = textView.textStorage as? ReaderStorage {
            storage.reset()
        } else {
            textView.textStorage?.setAttributedString(NSAttributedString())
        }
    }

    private func replace(_ segments: [MarkdownSegment], at line: Double, isExact: Bool) {
        let kept = SelectionKeeper(textView)
        anchors = []
        isScrolling = true
        // 完整交付的单段不需要追加，原生存储可避免逐格查询表格属性。
        // 是否需要连续布局仍按原文大小决定，独立于存储方式。
        let needsParts = !isExact && !(segments.count == 1 && segments[0].isLast)
        if (textView.textStorage is ReaderStorage) != needsParts {
            textView.layoutManager?.replaceTextStorage(needsParts ? ReaderStorage() : NSTextStorage())
        } else {
            clearStorage()
        }
        textView.layoutManager?.allowsNonContiguousLayout = !isExact
        // 长文档空闲时继续排完全文会占用大量内存。
        textView.layoutManager?.backgroundLayoutEnabled = isExact
        isSlow = !isExact
        pin = nil
        append(segments)
        kept.restore()
        textView.sizeToFit()
        isScrolling = false
        isReady = true
        scroll(toLine: line)
        onReady?()
    }

    private func append(_ segments: [MarkdownSegment]) {
        guard let storage = textView.textStorage else { return }
        storage.beginEditing()
        for segment in segments {
            let base = storage.length
            if let batched = storage as? ReaderStorage { batched.appendPart(segment.text) }
            else { storage.append(segment.text) }
            segment.text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: segment.text.length)) { value, _, _ in
                // 未设置时系统会返回自动生成的单元格，不能以是否为空判断。
                if let image = value as? ReaderImage, !(image.attachmentCell is ReaderImageCell) { image.attachmentCell = ReaderImageCell(image) }
            }
            anchors += segment.anchors.map { .init(location: $0.location + base, length: $0.length, line: $0.line, endLine: $0.endLine) }
        }
        storage.endEditing()
        if let pendingLine, let last = anchors.last, pendingLine <= Double(last.endLine) {
            scroll(toLine: pendingLine)
        }
    }

    @objc private func imageLoaded() { textView.needsDisplay = true }

    // MARK: 位置

    @objc private func scrolled() {
        guard !isScrolling else { return }
        // 总高度同时变化，说明是补排引起的位移，不是用户滚动。
        guard textView.frame.height == knownHeight else { knownHeight = textView.frame.height; return }
        pendingLine = nil
        updatePin()
        if let line = topLine { onScroll?(line) }
    }

    private var top: CGFloat { scroll.contentView.bounds.minY - textView.textContainerOrigin.y }

    private func updatePin() {
        guard !anchors.isEmpty, top > 0, let layout = textView.layoutManager, let container = textView.textContainer else { pin = nil; return }
        let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: top + 1), in: container)
        pin = (layout.characterIndexForGlyph(at: glyph), top - layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY)
    }

    @objc private func heightChanged() {
        guard !isScrolling, let pin, let layout = textView.layoutManager, pin.location < textView.textStorage?.length ?? 0 else { return }
        let y = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: pin.location), effectiveRange: nil).minY + pin.offset
        guard abs(y - top) > 0.5 else { return }
        isScrolling = true
        move(to: y + textView.textContainerOrigin.y)
        isScrolling = false
    }

    /// 可见区域顶部对应的源码行，小数表示在该段内的比例。
    public var topLine: Double? {
        guard !anchors.isEmpty, let layout = textView.layoutManager, let container = textView.textContainer else { return nil }
        guard top > 0 else { return 1 }
        let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: top + 1), in: container)
        let location = layout.characterIndexForGlyph(at: glyph)
        let anchor = anchors[max(0, index { $0.location <= location })]
        let fraction = Double(location - anchor.location) / Double(max(1, anchor.length))
        return Double(anchor.line) + min(max(fraction, 0), 0.999) * Double(anchor.endLine - anchor.line + 1)
    }

    public func scroll(toLine line: Double) {
        guard let last = anchors.last else { pendingLine = line; return }
        if !isComplete && line > Double(last.endLine) { pendingLine = line; return }
        pendingLine = nil
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let wasScrolling = isScrolling
        isScrolling = true
        defer { isScrolling = wasScrolling; updatePin(); knownHeight = textView.frame.height }
        guard line > 1 else { return move(to: 0) }
        let position = max(0, index { Double($0.line) <= line }), anchor = anchors[position]
        let fraction = min(max((line - Double(anchor.line)) / Double(anchor.endLine - anchor.line + 1), 0), 1)
        let location = anchor.location + min(Int(fraction * Double(anchor.length)), anchor.length - 1)
        // 连同前面几段一起排版，否则随后补排会把目标推开。
        let start = anchors[max(0, position - 8)].location
        // 未排版部分的高度是估计值，排好目标附近后位置会变化，重复到稳定为止。
        var previous = -CGFloat.infinity
        for _ in 0..<8 {
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: location, length: 1), actualCharacterRange: nil)
            if layout.allowsNonContiguousLayout {
                layout.ensureLayout(forCharacterRange: NSRange(location: start, length: location - start + 1))
            } else { layout.ensureLayout(for: container) }
            // 视图高度稍后才更新，不先同步会限制可滚动的范围。
            textView.sizeToFit()
            let y = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
            guard abs(y - previous) > 0.5 else { break }
            previous = y
            move(to: y + textView.textContainerOrigin.y)
            layout.ensureLayout(forBoundingRect: scroll.contentView.bounds.offsetBy(dx: 0, dy: -textView.textContainerOrigin.y), in: container)
        }
    }

    private func move(to y: CGFloat) {
        let limit = max(0, textView.frame.height - scroll.contentSize.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), limit)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// 满足条件的最后一项。锚点按位置和行号递增。
    private func index(_ isBefore: (MarkdownSegment.Anchor) -> Bool) -> Int {
        var low = 0, high = anchors.count
        while low < high {
            let middle = (low + high) / 2
            if isBefore(anchors[middle]) { low = middle + 1 } else { high = middle }
        }
        return low - 1
    }
}

final class ReaderTextView: NSTextView {
    var onLink: ((String) -> Void)?
    /// 系统会让宽度立即跟随滚动区域，从而每帧重新折行。改由 ReaderView 决定何时改变。
    var fixedWidth: CGFloat?

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(NSSize(width: fixedWidth ?? size.width, height: size.height))
    }

    /// 所有打开链接的途径都经过这里。系统默认会直接打开，必须拦截。
    override func clicked(onLink link: Any, at index: Int) {
        if let link = link as? String { onLink?(link) } else if let link = link as? URL { onLink?(link.absoluteString) }
    }
}

/// 替换全文后恢复选区。内容移动时选中离原位置最近的相同文字。
@MainActor public struct SelectionKeeper {
    private let view: NSTextView
    private let range: NSRange
    private let text: String

    public init(_ view: NSTextView) {
        self.view = view
        range = view.selectedRange()
        text = range.length > 0 && range.length < 100_000 ? (view.string as NSString).substring(with: range) : ""
    }

    public func restore() {
        guard !text.isEmpty else { return }
        let string = view.string as NSString, start = min(range.location, string.length)
        let after = string.range(of: text, range: NSRange(location: start, length: string.length - start))
        let before = string.range(of: text, options: .backwards, range: NSRange(location: 0, length: min(string.length, start + range.length)))
        let found = [after, before].filter { $0.location != NSNotFound }.min { abs($0.location - range.location) < abs($1.location - range.location) }
        view.setSelectedRange(found ?? NSRange(location: start, length: 0))
    }
}
