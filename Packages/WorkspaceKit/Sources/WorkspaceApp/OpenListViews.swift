import AppKit
import SwiftUI
import WorkbenchKit
import WorkspaceCore

/// 打开列表。`showsMore` 为 true 时每项显示“⋯”菜单。
struct OpenListView: View {
    let model: OpenListModel
    var showsMore = true
    static let rowHeight: CGFloat = 28, headerHeight: CGFloat = 26

    var body: some View {
        let items = model.items, selected = model.selected?.id
        if items.isEmpty {
            Text("没有匹配的内容").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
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
                    Text(item.title).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(item.note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxHeight: .infinity).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.note.isEmpty ? item.title : "\(item.title)，\(item.note)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            if showsMore, !commands.isEmpty {
                Menu { menu(commands) } label: { Image(systemName: "ellipsis").accessibilityLabel("\(item.title)的更多操作") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24).help("更多操作")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.rowHeight)
        .background(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.25)) : model.hovered == item.id ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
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

/// 空标签页和新窗口，直接列出可打开的内容。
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
        setAccessibilityLabel("打开")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func doCommand(by selector: Selector) { if !model.handle(selector) { super.doCommand(by: selector) } }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        (window?.firstResponder === self && model.handleKeyEquivalent(event)) || super.performKeyEquivalent(with: event)
    }
}

/// 新增的空白窗口。选择内容后，该窗口就地变为所选内容。
@MainActor
final class BlankPanel: PanelContent {
    let view: NSView
    let title = "新窗口"
    let restorableKind = PanelDescriptor.Kind.blank
    var onChange: (() -> Void)?

    init(id: UUID, launcher: Launcher, workbench: @escaping () -> WorkbenchController) {
        let model = OpenListModel(launcher: launcher)
        // 通过辅助功能点按时不会先改变焦点。
        model.willOpen = { workbench().focusChanged(id) }
        view = OpenListHost(model: model, content: EmptyTabView(model: model) { workbench().search(nil) })
    }
}

/// ⌘P 搜索面板。
@MainActor
final class SearchPalette: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let launcher: Launcher
    private(set) var panel: NSPanel?
    private(set) var model: OpenListModel?
    private weak var parent: NSWindow?

    init(launcher: Launcher) { self.launcher = launcher }

    func toggle(over window: NSWindow?) {
        if panel != nil { return close() }
        let panel = make()
        parent = window
        let size = panel.frame.size, area = window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let frame = window?.frame ?? area
        // 位于窗口上部居中，但不超出屏幕。
        panel.setFrameOrigin(NSPoint(x: max(area.minX, min(area.maxX - size.width, frame.midX - size.width / 2)),
                                     y: max(area.minY, min(area.maxY, frame.maxY - 70) - size.height)))
        panel.makeKeyAndOrderFront(nil)
    }

    /// 创建面板，不显示。
    func make() -> NSPanel {
        let model = OpenListModel(launcher: launcher, isSearch: true)
        let created = PalettePanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        created.title = "搜索并打开"
        created.titleVisibility = .hidden
        created.titlebarAppearsTransparent = true
        created.isReleasedWhenClosed = false
        created.hidesOnDeactivate = true
        created.animationBehavior = .none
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
            guard let created, NSWorkspace.shared.isVoiceOverEnabled else { return }
            NSAccessibility.post(element: created, notification: .announcementRequested,
                                 userInfo: [.announcement: "\(item.title)，\(item.note)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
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
        closing.delegate = nil
        closing.close()
        // 键盘焦点回到原窗口。因点按其他窗口而关闭时不抢焦点。
        if wasKey { parent?.makeKey() }
    }

    /// 面板打开时，菜单命令仍会发给主窗口，因此先关闭面板。编辑类按键留给输入框。
    private func handle(_ event: NSEvent) -> Bool {
        if model?.handleKeyEquivalent(event) == true { return true }
        guard event.modifierFlags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased(), !"xcvazqh".contains(key),
              key != "p" || event.modifierFlags.contains(.shift) else { return false }
        close()
        return key == "w"
    }

    func windowDidResignKey(_ notification: Notification) { close() }
    func controlTextDidChange(_ notification: Notification) { if let field = notification.object as? NSTextField { model?.query = field.stringValue } }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool { model?.handle(command) ?? false }
}

private final class PalettePanel: NSPanel {
    var onKeyEquivalent: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { onKeyEquivalent?(event) == true || super.performKeyEquivalent(with: event) }
}

private final class PaletteView: NSVisualEffectView {
    let field = NSTextField()

    init(model: OpenListModel) {
        super.init(frame: NSRect(x: 0, y: 0, width: 560, height: 420))
        material = .popover
        state = .active
        field.placeholderString = "搜索项目、服务器、终端或账号"
        field.font = .systemFont(ofSize: 18)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("搜索并打开")
        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 16, weight: .regular)
        let separator = NSBox()
        separator.boxType = .separator
        let list = NSHostingView(rootView: OpenListScroll(model: model, showsMore: false) { EmptyView() })
        list.sizingOptions = []
        // 内容在标题栏区域内，不需要再留出安全区。
        list.safeAreaRegions = []
        let hint = NSTextField(labelWithString: "↑↓ 选择　↩ 打开　⌘↩ 在新标签页打开")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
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
            hint.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), hint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}
