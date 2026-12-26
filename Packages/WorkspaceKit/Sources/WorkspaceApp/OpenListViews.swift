import AppKit
import SwiftUI
import WorkbenchKit
import WorkspaceCore

/// 三个搜索入口共用选中标记。增强对比度时增加轮廓，避免只靠底色辨认。
struct SearchSelection: ViewModifier {
    let selected: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background(selected ? Color.accentColor.opacity(0.24) : .clear, in: .rect(cornerRadius: 6))
            .overlay {
                if selected && contrast == .increased {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(.primary, lineWidth: 2).allowsHitTesting(false)
                }
            }
    }
}

/// 打开列表。`showsMore` 为 true 时每项显示“⋯”菜单。
struct OpenListView: View {
    let model: OpenListModel
    var showsMore = true
    static let rowHeight: CGFloat = 28, headerHeight: CGFloat = 26

    var body: some View {
        let items = model.items, selected = model.selected?.id
        if items.isEmpty {
            VStack(spacing: 6) {
                Text(model.emptyTitle).font(.headline)
                Text("缩短关键词或清空搜索，按 Esc 返回").foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, minHeight: 80).accessibilityElement(children: .combine)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index == 0 || items[index - 1].section != item.section {
                        Text(item.section.rawValue).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(height: Self.headerHeight, alignment: .bottomLeading).padding(.horizontal, 8).padding(.bottom, 2)
                            .accessibilityAddTraits(.isHeader)
                    }
                    row(item, isSelected: item.id == selected).id(item.id)
                }
            }
        }
    }

    private func row(_ item: OpenItem, isSelected: Bool) -> some View {
        let commands = model.launcher.commands(for: item)
        return HStack(spacing: 2) {
            Button { model.open(item, inNewTab: NSEvent.modifierFlags.contains(.command)) } label: {
                HStack(spacing: 8) {
                    Image(systemName: item.symbol).frame(width: 18).foregroundStyle(.secondary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).lineLimit(1).truncationMode(.middle)
                        if !item.subtitle.isEmpty {
                            Text(item.subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 8)
                    Text(item.note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .layoutPriority(item.subtitle.isEmpty ? 0 : 1)
                }
                .frame(maxHeight: .infinity).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.spokenLabel)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            if showsMore, !commands.isEmpty {
                Menu { menu(commands) } label: { Image(systemName: "ellipsis").accessibilityLabel("\(item.title)的更多操作") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24).help("更多操作")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: item.subtitle.isEmpty ? Self.rowHeight : 44)
        .modifier(SearchSelection(selected: isSelected))
        .background(!isSelected && model.hovered == item.id ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
        .onHover { inside in
            if inside { model.hovered = item.id } else if model.hovered == item.id { model.hovered = nil }
        }
        .contextMenu { menu(commands) }
        .help(item.detail)
    }

    private func menu(_ commands: [OpenCommand]) -> some View {
        ForEach(commands) { command in Button(command.title, role: command.isDestructive ? .destructive : nil) { model.run(command) } }
    }
}

/// 可滚动，并让键盘选中的项保持可见。
struct OpenListScroll<Header: View>: View {
    let model: OpenListModel
    var showsMore = true
    var maxWidth: CGFloat = .infinity
    @ViewBuilder var header: Header

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    header
                    OpenListView(model: model, showsMore: showsMore)
                }
                .padding(8).frame(maxWidth: maxWidth).frame(maxWidth: .infinity)
            }
            .onChange(of: model.selected?.id) { _, id in if let id { proxy.scrollTo(id) } }
        }
    }
}

/// 空标签页和新面板，直接列出可打开的内容。
struct EmptyTabView: View {
    let model: OpenListModel
    let search: () -> Void

    var body: some View {
        OpenListScroll(model: model, maxWidth: 560) {
            HStack {
                Text("打开").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: search) { Label("搜索 ⌘P", systemImage: "magnifyingglass") }
            }
            .padding(.horizontal, 8).padding(.top, 16)
        }
    }
}

/// 接收方向键、回车与 Esc 的容器。列表本身不含输入框，由它作为第一响应者。
final class OpenListHost: NSView {
    private let model: OpenListModel

    init(model: OpenListModel, content: some View) {
        self.model = model
        super.init(frame: .zero)
        let hosting = NSHostingView(rootView: content)
        hosting.autoresizingMask = [.width, .height]
        // 尺寸由外部决定，不随列表长短改变窗口。
        hosting.sizingOptions = []
        addSubview(hosting)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("打开")
        setAccessibilityHelp("使用方向键选择，回车确认")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func doCommand(by selector: Selector) { if !model.handle(selector) { super.doCommand(by: selector) } }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        (window?.firstResponder === self && model.handleKeyEquivalent(event)) || super.performKeyEquivalent(with: event)
    }
}

/// 新增的空白面板。选择内容后，该窗口就地变为所选内容。
@MainActor
final class BlankPanel: PanelContent {
    let view: NSView
    let title = "新面板"
    let restorableKind = PanelDescriptor.Kind.blank
    var onChange: (() -> Void)?

    init(id: UUID, launcher: Launcher, workbench: @escaping () -> WorkbenchController) {
        let model = OpenListModel(launcher: launcher)
        // 通过辅助功能点按时不会先改变焦点。
        model.willOpen = { workbench().focusChanged(id) }
        view = OpenListHost(model: model, content: EmptyTabView(model: model) { workbench().search(nil) })
    }
}

/// 同一入口同时只有一个查询框。复用它的编辑器，避免每次开关都留下新的文本布局对象。
@MainActor final class PaletteEditor {
    private var editor: NSTextView?

    func forField(_ client: Any?, in window: NSWindow) -> NSTextView? {
        // 正文查找中的目录、扩展名等其他控件仍使用各自的系统编辑器。
        guard let field = client as? NSTextField, field === window.initialFirstResponder else { return nil }
        if let editor { return editor }
        let made = NSTextView(usingTextLayoutManager: true)
        made.isFieldEditor = true
        made.isRichText = false
        editor = made
        return made
    }

    func finish(in window: NSWindow) {
        guard let field = window.initialFirstResponder as? NSTextField, let editor else { return }
        field.delegate = nil
        field.abortEditing()
        editor.string = ""
    }
}

/// ⌘P 搜索面板。
@MainActor
final class SearchPalette: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let launcher: Launcher
    private(set) var panel: NSPanel?
    private(set) var model: OpenListModel?
    private weak var parent: NSWindow?
    private let queryEditor = PaletteEditor()

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        queryEditor.forField(client, in: sender)
    }

    init(launcher: Launcher) { self.launcher = launcher }

    func toggle(over window: NSWindow?, tabsOnly: Bool = false) {
        if panel != nil {
            let sameMode = model?.tabsOnly == tabsOnly
            close()
            if sameMode { return }
        }
        let panel = make(tabsOnly: tabsOnly)
        parent = window
        panel.present(over: window)
    }

    /// 创建面板，不显示。
    func make(tabsOnly: Bool = false) -> PalettePanel {
        let model = OpenListModel(launcher: launcher, isSearch: true, tabsOnly: tabsOnly)
        let created = PalettePanel(title: tabsOnly ? "全部标签" : "搜索并打开", size: NSSize(width: 560, height: 420))
        let content = PaletteView(model: model)
        content.field.delegate = self
        created.contentView = content
        created.initialFirstResponder = content.field
        created.delegate = self
        created.onKeyEquivalent = { [weak self] in self?.handle($0) ?? false }
        model.willOpen = { [weak self] in self?.close() }
        model.onCancel = { [weak self] in self?.close() }
        model.onMove = { [weak created] item in
            // 焦点仍在输入框，旁白不会自动读出选中项。
            created?.announce(item.spokenLabel)
        }
        self.model = model
        panel = created
        return created
    }

    func close() {
        guard let closing = panel else { return }
        let wasKey = closing.isKeyWindow
        panel = nil
        model = nil
        queryEditor.finish(in: closing)
        closing.delegate = nil
        closing.close()
        // 键盘焦点回到原窗口。因点按其他窗口而关闭时不抢焦点。
        if wasKey { parent?.makeKey() }
    }

    /// 面板打开时，菜单命令仍会发给主窗口，因此先关闭面板。编辑类按键留给输入框。
    private func handle(_ event: NSEvent) -> Bool {
        if (panel?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        if model?.handleKeyEquivalent(event) == true { return true }
        guard event.modifierFlags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased(), !"xcvazqh".contains(key),
              key != "p" || !event.modifierFlags.intersection([.shift, .option]).isEmpty else { return false }
        close()
        return key == "w"
    }

    func windowDidResignKey(_ notification: Notification) { close() }
    func controlTextDidChange(_ notification: Notification) { if let field = notification.object as? NSTextField { model?.query = field.stringValue } }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool { !textView.hasMarkedText() && (model?.handle(command) ?? false) }
}

final class PalettePanel: NSPanel {
    convenience init(title: String, size: NSSize) {
        self.init(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        self.title = title
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
        animationBehavior = .none
    }

    func present(over window: NSWindow?) {
        let size = self.frame.size, area = window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let frame = window?.frame ?? area
        // 位于窗口上部居中，但不超出屏幕。
        setFrameOrigin(NSPoint(x: max(area.minX, min(area.maxX - size.width, frame.midX - size.width / 2)),
                                     y: max(area.minY, min(area.maxY, frame.maxY - 70) - size.height)))
        makeKeyAndOrderFront(nil)
    }

    func announce(_ text: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    var onKeyEquivalent: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { onKeyEquivalent?(event) == true || super.performKeyEquivalent(with: event) }
}

private struct SearchHint: View {
    let model: OpenListModel

    var body: some View {
        HStack(spacing: 12) {
            Text("↑↓ 选择")
            Text(model.hint).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }.font(.system(size: 11)).foregroundStyle(.secondary)
    }
}

private final class PaletteView: NSVisualEffectView {
    let field = NSTextField()

    init(model: OpenListModel) {
        super.init(frame: NSRect(x: 0, y: 0, width: 560, height: 420))
        material = .popover
        state = .active
        field.placeholderString = model.tabsOnly ? "搜索标签、面板或提醒" : "搜索面板、项目、服务器或账号，输入 > 查找操作"
        field.font = .systemFont(ofSize: 18)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(model.tabsOnly ? "搜索全部标签" : "搜索并打开")
        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 16, weight: .regular)
        let separator = NSBox()
        separator.boxType = .separator
        let list = NSHostingView(rootView: OpenListScroll(model: model, showsMore: false) { EmptyView() })
        list.sizingOptions = []
        // 内容在标题栏区域内，不需要再留出安全区。
        list.safeAreaRegions = []
        let hint = NSHostingView(rootView: SearchHint(model: model))
        hint.sizingOptions = []
        hint.safeAreaRegions = []
        for view in [icon, field, separator, list, hint] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), icon.centerYAnchor.constraint(equalTo: field.centerYAnchor), icon.widthAnchor.constraint(equalToConstant: 20),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8), field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            field.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            separator.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12), separator.leadingAnchor.constraint(equalTo: leadingAnchor), separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            list.topAnchor.constraint(equalTo: separator.bottomAnchor), list.leadingAnchor.constraint(equalTo: leadingAnchor), list.trailingAnchor.constraint(equalTo: trailingAnchor),
            list.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -6),
            hint.heightAnchor.constraint(equalToConstant: 18), hint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            hint.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), hint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}
