import AppKit
import SwiftUI
import WorkbenchKit
import WorkspaceCore

/// 三个搜索入口共用选中标记。增强对比度时增加轮廓，避免只靠底色辨认。
struct SearchSelection: ViewModifier {
    let selected: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var solid

    func body(content: Content) -> some View {
        content
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(solid ? Color(nsColor: .controlBackgroundColor) : Color.accentColor.opacity(0.16))
                }
            }
            .overlay {
                if selected && (contrast == .increased || solid) {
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
                Text("缩短关键词或清空搜索，按 Esc 返回").foregroundStyle(Color.primary.opacity(0.82))
            }.frame(maxWidth: .infinity, minHeight: 80).accessibilityElement(children: .combine)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index == 0 || items[index - 1].heading != item.heading {
                        Text(item.heading).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.82))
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
                    if item.section == .opened {
                        Image(systemName: item.symbol).font(.system(size: 14, weight: .medium))
                            .frame(width: 28, height: 28)
                            .foregroundStyle(.primary)
                            .background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: 7))
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: item.symbol).frame(width: 18).foregroundStyle(Color.primary.opacity(0.82)).accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).fontWeight(item.section == .opened ? .semibold : .regular)
                            .lineLimit(1).truncationMode(.middle)
                        if !item.subtitle.isEmpty {
                            Text(item.subtitle).font(.system(size: 12)).foregroundStyle(Color.primary.opacity(0.82))
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 8)
                    Text(item.note).font(.system(size: 12)).foregroundStyle(Color.primary.opacity(0.82)).lineLimit(1).truncationMode(.middle)
                        .layoutPriority(item.subtitle.isEmpty ? 0 : 1)
                    if item.section == .opened {
                        Image(systemName: "return").opacity(isSelected ? 1 : 0).accessibilityHidden(true)
                    }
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
        .frame(height: item.subtitle.isEmpty ? Self.rowHeight : 48)
        .modifier(SearchSelection(selected: isSelected))
        .background(!isSelected && model.hovered == item.id ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
        .onHover { inside in
            if inside { model.hovered = item.id } else if model.hovered == item.id { model.hovered = nil }
        }
        .contextMenu { menu(commands) }
        .help(item.help)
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
            .onChange(of: model.selected?.id, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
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
                Text("打开").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: search) {
                    ViewThatFits {
                        Label("搜索并打开 ⌘P", systemImage: "magnifyingglass")
                        Image(systemName: "magnifyingglass")
                    }
                }
                .accessibilityLabel("搜索并打开").help("搜索并打开（⌘P）")
            }
            .padding(.horizontal, 8).padding(.top, 16)
            ViewThatFits(in: .horizontal) {
                Text("↑↓ 选择　↩ 打开　⌘↩ 在新标签页打开")
                Text("↑↓ 选择　↩ 打开")
            }
            .font(.system(size: 12)).foregroundStyle(Color.primary.opacity(0.82)).padding(.horizontal, 8)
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
    let files: FilePalette
    private var presents = false
    private var origin: UUID?
    private(set) var panel: NSPanel?
    private(set) var model: OpenListModel?
    private weak var parent: NSWindow?
    private let queryEditor = PaletteEditor()

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        queryEditor.forField(client, in: sender)
    }

    init(launcher: Launcher) {
        self.launcher = launcher
        self.files = FilePalette(projects: launcher.projects)
        super.init()
        self.files.opened = self
    }

    func toggle(over window: NSWindow?, tabsOnly: Bool = false) {
        if panel != nil {
            let sameMode = model?.tabsOnly == tabsOnly
            close()
            if sameMode { return }
        }
        let panel = make(tabsOnly: tabsOnly)
        parent = window
        presents = true
        panel.present(over: window)
    }

    /// 创建面板，不显示。
    func make(tabsOnly: Bool = false, query: String = "") -> PalettePanel {
        let model = OpenListModel(launcher: launcher, isSearch: true, tabsOnly: tabsOnly)
        let title = tabsOnly ? "全部标签" : "搜索并打开"
        model.query = query
        let desk = launcher.workbench()
        origin = desk.focusedPanel
        parent = desk.focusedWindow.flatMap(desk.window)
        let created = PalettePanel(title: title, size: tabsOnly ? NSSize(width: 560, height: 420) : PalettePanel.searchSize)
        let list = NSHostingView(rootView: VStack(spacing: 0) {
            Divider()
            OpenListScroll(model: model, showsMore: false) { EmptyView() }
            Divider()
            SearchHint(model: model).padding(.horizontal, 16).padding(.vertical, 12)
        })
        list.sizingOptions = []
        list.safeAreaRegions = []
        let content = SearchSurface(title: title, scope: tabsOnly ? nil : .opened, root: launcher.projects.current?.session.path,
                                    placeholder: tabsOnly ? "搜索标签、面板或提醒" : "切换面板、打开项目或服务器，输入 > 查找操作",
                                    query: query, list: list) { [weak self] in self?.switchScope($0) }
        content.field.delegate = self
        created.contentView = content
        created.initialFirstResponder = content.field
        created.delegate = self
        created.onKeyEquivalent = { [weak self] in self?.handle($0) ?? false }
        model.willOpen = { [weak self] in self?.close() }
        model.onCancel = { [weak self] in self?.close() }
        model.onProblem = { [weak created] in created?.announce($0) }
        model.onMove = { [weak created] item in
            // 焦点仍在输入框，旁白不会自动读出选中项。
            created?.announce(item.spokenLabel)
        }
        self.model = model
        panel = created
        return created
    }

    func showOpened(query: String, display: Bool) {
        let created = make(query: query)
        presents = display
        if display { created.present(over: parent) }
    }

    func switchScope(_ scope: SearchScope) {
        guard scope != .opened, let model, !model.tabsOnly,
              (panel?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        let desk = launcher.workbench()
        guard let id = origin, desk.focusedPanel == id, desk.focusedWindow.flatMap(desk.window) === parent,
              launcher.projects.current != nil || (desk.content(id) as? TerminalPanel)?.currentDirectory != nil else {
            model.unavailable("请先切到项目面板，或按 ⌘O 选择文件夹")
            return
        }
        let display = presents, term = model.query
        close()
        files.show(id, scope: scope, term: term, display: display)
    }

    func close() {
        guard let closing = panel else { return }
        let wasKey = closing.isKeyWindow
        panel = nil
        model = nil
        presents = false
        origin = nil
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
        if let next = SearchScope.shortcut(event), next != .opened, model?.tabsOnly == false {
            switchScope(next)
            return true
        }
        guard event.modifierFlags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased(), !"xcvazqh".contains(key),
              key != "p" || !event.modifierFlags.intersection([.shift, .option]).isEmpty else { return false }
        close()
        return key == "w"
    }

    func windowDidResignKey(_ notification: Notification) { close() }
    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === panel?.initialFirstResponder,
              (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        model?.query = field.stringValue
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool { !textView.hasMarkedText() && (model?.handle(command) ?? false) }
}

final class PalettePanel: NSPanel {
    static let searchSize = NSSize(width: 680, height: 520)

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
        let area = window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let frame = window?.frame ?? area
        if contentView is SearchSurface {
            let width = min(self.frame.width, max(500, frame.width - 24), area.width)
            setContentSize(NSSize(width: width, height: min(self.frame.height, area.height)))
        }
        let size = self.frame.size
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
            if model.problem == nil { Text("↑↓ 选择") }
            Text(model.hint).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if model.problem == nil && model.selected != nil { Text("Esc 返回") }
        }.font(.system(size: 12)).foregroundStyle(model.problem == nil ? Color.primary.opacity(0.82) : .primary)
    }
}
