import AppKit
import ReaderKit
import SwiftUI

struct MarkdownPane: NSViewRepresentable {
    let content: CodeContent
    let source: MarkdownSource
    let mode: MarkdownMode
    let identity: String
    let resources: MarkdownResources
    let jump: FileViewerModel.Jump?
    let onLink: (String) -> Void
    var onScroll: ((Double) -> Void)?

    func makeNSView(context: Context) -> MarkdownContainer { MarkdownContainer() }
    func updateNSView(_ view: MarkdownContainer, context: Context) {
        view.reader.onLink = onLink
        view.onScroll = onScroll
        view.show(content, source: source, mode: mode, identity: identity, resources: resources)
        view.follow(jump)
    }
    static func dismantleNSView(_ view: MarkdownContainer, coordinator: ()) { view.reader.close() }
}

/// 源码与阅读视图。两者始终保留，切换时按源码行对齐，各自的选区和查找状态不丢失。
final class MarkdownContainer: NSView {
    /// 超过此长度时，阅读内容排好前先显示源码。
    private static let largeLength = 1 << 20
    private static let narrowWidth: CGFloat = 560

    let code = CodeContainer()
    let reader = ReaderView()
    private let divider = NSBox()
    private(set) var mode: MarkdownMode?
    /// 当前阅读位置，只随用户滚动或跳转变化。来回切换不会累积误差。
    private(set) var line = 1.0
    private var source: MarkdownSource?
    private var identity: String?
    private var resources: MarkdownResources?
    private var jump: FileViewerModel.Jump?
    var onScroll: ((Double) -> Void)?
    /// 阅读视图尚未载入当前内容。仅看源码时不排版。
    private var isStale = true

    init() {
        super.init(frame: .zero)
        code.textView.setAccessibilityLabel("Markdown 源码")
        divider.boxType = .separator
        [code, reader, divider].forEach(addSubview)
        code.onScroll = { [weak self] in self?.scrolled($0, isReader: false) }
        reader.onScroll = { [weak self] in self?.scrolled($0, isReader: true) }
        reader.onReady = { [weak self] in
            guard let self else { return }
            self.loadedIdentity = self.identity
            self.arrange()
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var showsReader: Bool { mode != .source && (loadedIdentity == identity || !isLarge) }
    private var showsCode: Bool { mode != .reading || !showsReader }
    private var isLarge: Bool { (source?.text.utf8.count ?? 0) > Self.largeLength }
    /// 阅读视图中已有内容的文件。
    private var loadedIdentity: String?

    func show(_ content: CodeContent, source: MarkdownSource, mode: MarkdownMode, identity: String, resources: MarkdownResources) {
        let isSame = identity == self.identity
        if source.id != self.source?.id {
            line = isSame ? MarkdownSource.relocate(line, from: self.source?.headings ?? [], to: source.headings) : 1
            if !isSame {
                reader.cancel()
                loadedIdentity = nil
                reader.isHidden = true
            }
            self.source = source
            self.identity = identity
            isStale = true
            code.show(content, identity: identity)
            code.scroll(toLine: line)
        }
        // 目录可能在内容之后送达。
        self.source = source
        if resources != self.resources {
            self.resources = resources
            isStale = true
        }
        let isSwitching = mode != self.mode
        self.mode = mode
        if isStale, mode != .source {
            isStale = false
            reader.load(source, resources: resources, at: line)
        }
        if isSwitching || !isSame { arrange() }
    }

    func follow(_ jump: FileViewerModel.Jump?) {
        guard let jump, jump != self.jump else { return }
        self.jump = jump
        line = Double(jump.line)
        align()
        if jump.highlight && showsCode { code.highlight(jump.line) }
    }

    private func scrolled(_ line: Double, isReader: Bool) {
        // 隐藏或调整尺寸时的位置变化不是用户操作。
        guard !isArranging, isReader ? showsReader : showsCode else { return }
        self.line = line
        onScroll?(line)
        guard showsReader, showsCode else { return }
        if isReader { code.scroll(toLine: line) } else { reader.scroll(toLine: line) }
    }

    private func align() {
        if showsCode { code.scroll(toLine: line) }
        if showsReader { reader.scroll(toLine: line) }
    }

    private var isArranging = false

    private func arrange() {
        let hadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        needsLayout = true
        layoutSubtreeIfNeeded()
        align()
        // 隐藏的视图不能继续接收键盘输入。
        if hadFocus, let current = window?.firstResponder as? NSView, current.isHiddenOrHasHiddenAncestor {
            window?.makeFirstResponder(showsReader ? reader.focusView : code.textView)
        }
    }

    override func layout() {
        super.layout()
        isArranging = true
        defer { isArranging = false }
        let both = showsReader && showsCode, isNarrow = bounds.width < Self.narrowWidth
        code.isHidden = !showsCode
        reader.isHidden = !showsReader || (reader.isReady && loadedIdentity == nil)
        divider.isHidden = !both
        guard both else {
            (showsReader ? reader : code).frame = bounds
            return
        }
        // 面板较窄时改为上下排列。
        if isNarrow {
            let half = (bounds.height / 2).rounded()
            code.frame = NSRect(x: 0, y: 0, width: bounds.width, height: half)
            divider.frame = NSRect(x: 0, y: half, width: bounds.width, height: 1)
            reader.frame = NSRect(x: 0, y: half + 1, width: bounds.width, height: max(0, bounds.height - half - 1))
        } else {
            let half = (bounds.width / 2).rounded()
            code.frame = NSRect(x: 0, y: 0, width: half, height: bounds.height)
            divider.frame = NSRect(x: half, y: 0, width: 1, height: bounds.height)
            reader.frame = NSRect(x: half + 1, y: 0, width: max(0, bounds.width - half - 1), height: bounds.height)
        }
    }
}

/// 供性能基线使用：不依赖项目会话，直接驱动同一套读取、解析与视图。
@_spi(Bench) @MainActor public final class MarkdownPreview {
    private let container = MarkdownContainer()
    private let content: CodeContent
    private var source: MarkdownSource
    private let resources: MarkdownResources
    public var mode: MarkdownMode { didSet { update() } }
    public var view: NSView { container }

    /// 返回时首屏内容已就绪。
    public static func load(_ path: String, mode: MarkdownMode, size: NSSize) async -> MarkdownPreview {
        let (state, source) = await Task.detached(priority: .userInitiated) {
            FileViewerModel.prepare(path, isMarkdown: true)
        }.value
        guard case let .text(content, _) = state, let source else { fatalError("样本不可读") }
        let preview = MarkdownPreview(content, source, (path as NSString).deletingLastPathComponent, mode, size)
        // 大文件在阅读内容就绪前先显示源码，此时已经可读。
        while preview.container.reader.isHidden == false, !preview.container.reader.isReady { try? await Task.sleep(for: .milliseconds(1)) }
        return preview
    }

    private init(_ content: CodeContent, _ source: MarkdownSource, _ directory: String, _ mode: MarkdownMode, _ size: NSSize) {
        self.content = content
        self.source = source
        self.mode = mode
        resources = MarkdownResources(directory: directory, root: directory)
        container.frame = NSRect(origin: .zero, size: size)
        update()
    }

    private func update() {
        container.show(content, source: source, mode: mode, identity: "bench", resources: resources)
        container.layoutSubtreeIfNeeded()
    }

    public func scroll(toLine line: Double) { container.follow(.init(line: Int(line))) }
    public func finish() async {
        source = await Task.detached(priority: .userInitiated) { [source] in source.outlined() }.value
        await container.reader.finishLoading()
    }
    public func close() { container.reader.close() }
}
