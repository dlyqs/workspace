import AppKit
import SwiftUI

enum SearchScope: Int, CaseIterable {
    case opened, files, text

    var title: String {
        switch self {
        case .opened: "已打开"
        case .files: "文件"
        case .text: "正文"
        }
    }

    var hint: String {
        switch self {
        case .opened: "切换面板或打开项目与服务器（⌘P）"
        case .files: "查找项目文件（⌥⌘O）"
        case .text: "查找项目正文（⇧⌘F）"
        }
    }

    static func shortcut(_ event: NSEvent) -> Self? {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "p" where flags == .command: return .opened
        case "o" where flags == [.option, .command]: return .files
        case "f" where flags == [.shift, .command]: return .text
        default: return nil
        }
    }
}

/// 搜索框由 AppKit 持有，目录和扩展名输入仍使用各自的编辑器。
final class SearchSurface: NSView {
    let field = NSTextField()
    private let scope: SearchScope?
    private let change: (SearchScope) -> Void

    init(title: String, scope: SearchScope?, root: String?, placeholder: String, query: String,
         list: NSView, change: @escaping (SearchScope) -> Void) {
        self.scope = scope
        self.change = change
        super.init(frame: .zero)
        field.stringValue = query
        field.placeholderString = placeholder
        field.font = .systemFont(ofSize: 18)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(title)
        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 16, weight: .regular)
        for view in [icon, field, list] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        if let scope {
            let picker = NSSegmentedControl(labels: SearchScope.allCases.map(\.title), trackingMode: .selectOne,
                                            target: self, action: #selector(selectScope))
            picker.selectedSegment = scope.rawValue
            picker.setAccessibilityLabel("查找范围")
            for item in SearchScope.allCases {
                picker.setWidth(item == .opened ? 68 : 56, forSegment: item.rawValue)
                picker.setToolTip(item.hint, forSegment: item.rawValue)
            }
            let path = NSTextField(labelWithString: root.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "先选择项目或打开文件夹（⌘O）")
            path.alignment = .right
            path.font = .systemFont(ofSize: 12)
            path.textColor = .labelColor
            path.lineBreakMode = .byTruncatingHead
            path.toolTip = root
            if let root { path.setAccessibilityLabel("项目根目录 " + root) }
            path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            for view in [picker, path] as [NSView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view)
            }
            NSLayoutConstraint.activate([
                picker.leadingAnchor.constraint(equalTo: icon.leadingAnchor),
                picker.topAnchor.constraint(equalTo: topAnchor, constant: 12),
                path.leadingAnchor.constraint(equalTo: picker.trailingAnchor, constant: 12),
                path.trailingAnchor.constraint(equalTo: field.trailingAnchor),
                path.centerYAnchor.constraint(equalTo: picker.centerYAnchor),
                field.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 12),
            ])
        } else {
            field.topAnchor.constraint(equalTo: topAnchor, constant: 14).isActive = true
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: field.centerYAnchor), icon.widthAnchor.constraint(equalToConstant: 20),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            list.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12),
            list.leadingAnchor.constraint(equalTo: leadingAnchor), list.trailingAnchor.constraint(equalTo: trailingAnchor),
            list.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }

    @objc private func selectScope(_ picker: NSSegmentedControl) {
        guard let scope, let next = SearchScope(rawValue: picker.selectedSegment) else { return }
        picker.selectedSegment = scope.rawValue
        if next != scope { change(next) }
    }
}

struct SearchFooter: View {
    let feedback: FileFeedback
    var keepsResults = false
    let canOpen: Bool
    let open: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(feedback.message ?? "↑↓ 预览　↩ " + feedback.destination + (keepsResults ? "并保留结果" : "") + "　⌘↩ 新标签页　Esc 返回")
                .font(.system(size: 12)).lineLimit(2).foregroundStyle(feedback.message == nil ? Color.primary.opacity(0.82) : .primary)
            Spacer(minLength: 0)
            Button("打开", action: open).disabled(!canOpen)
        }.padding(.horizontal, 16).padding(.vertical, 9)
    }
}

struct SearchContext: View {
    let path: String
    let line: Int
    let previous: String
    let current: Text
    let next: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(path) · 第 \(line) 行").lineLimit(1).truncationMode(.middle).font(.system(size: 12, weight: .medium)).help(path)
            Group {
                if !previous.isEmpty { Text(verbatim: previous).foregroundStyle(Color.primary.opacity(0.82)).lineLimit(1) }
                current.lineLimit(2)
                if !next.isEmpty { Text(verbatim: next).foregroundStyle(Color.primary.opacity(0.82)).lineLimit(1) }
            }.font(.system(size: 13, design: .monospaced))
        }
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 10)
        .background(Color(nsColor: .textBackgroundColor))
    }
}
