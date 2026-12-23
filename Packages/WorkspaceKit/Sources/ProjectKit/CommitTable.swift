import AppKit
import GitKit
import SwiftUI

/// 提交列表。行内容直接绘制，滚动十万条历史时只创建可见行。
struct CommitTable: NSViewRepresentable {
    let rows: [GitLogModel.Row]
    let refs: [String: [GitRef]]
    let head: String?
    let branch: String?
    let selection: String?
    let onSelect: (String?) -> Void
    let onReachEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        for (id, title, width) in [("subject", "提交", 420.0), ("author", "作者", 90.0), ("date", "时间", 118.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            column.minWidth = id == "subject" ? 160 : 60
            column.resizingMask = id == "subject" ? [] : .userResizingMask
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.rowHeight = 22
        table.intercellSpacing = NSSize(width: 6, height: 0)
        table.style = .plain
        table.usesAlternatingRowBackgroundColors = false
        table.allowsEmptySelection = true
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.setAccessibilityLabel("提交历史")
        let scroll = CommitScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let coordinator = context.coordinator, previous = coordinator.parent
        coordinator.parent = self
        coordinator.isUpdating = true
        defer { coordinator.isUpdating = false }
        if previous?.rows != rows || previous?.refs != refs || previous?.head != head || previous?.branch != branch {
            let old = previous?.rows ?? []
            if rows.count > old.count, !old.isEmpty, rows[old.count - 1] == old.last, rows[0] == old[0], previous?.refs == refs {
                // 翻页只追加，不影响已显示的行。
                table.insertRows(at: IndexSet(old.count..<rows.count))
            } else {
                table.reloadData()
            }
        }
        let index = selection.flatMap { id in rows.firstIndex { $0.id == id } } ?? -1
        if table.selectedRow != index {
            if index >= 0 { table.selectRowIndexes([index], byExtendingSelection: false) } else { table.deselectAll(nil) }
        }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: CommitTable?
        var isUpdating = false
        private let formatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            return formatter
        }()

        func numberOfRows(in tableView: NSTableView) -> Int { parent?.rows.count ?? 0 }

        func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
            guard let parent, let column, parent.rows.indices.contains(index) else { return nil }
            let row = parent.rows[index]
            if index >= parent.rows.count - 50 {
                // 更新视图期间不能直接修改模型。
                DispatchQueue.main.async { [weak self] in self?.parent?.onReachEnd() }
            }
            if column.identifier.rawValue == "subject" {
                let cell = table.makeView(withIdentifier: column.identifier, owner: nil) as? CommitCell ?? CommitCell()
                cell.identifier = column.identifier
                cell.show(row, refs: parent.refs[row.id] ?? [], isHead: row.id == parent.head, branch: parent.branch)
                return cell
            }
            let cell = table.makeView(withIdentifier: column.identifier, owner: nil) as? NSTableCellView ?? {
                let cell = NSTableCellView(), field = NSTextField(labelWithString: "")
                field.font = .systemFont(ofSize: 11)
                field.textColor = .secondaryLabelColor
                field.lineBreakMode = .byTruncatingTail
                field.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(field)
                cell.textField = field
                cell.identifier = column.identifier
                NSLayoutConstraint.activate([
                    field.leadingAnchor.constraint(equalTo: cell.leadingAnchor), field.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                    field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
                return cell
            }()
            cell.textField?.stringValue = column.identifier.rawValue == "author" ? row.commit.author : formatter.string(from: row.commit.date)
            cell.toolTip = column.identifier.rawValue == "author" ? "\(row.commit.author) <\(row.commit.email)>" : nil
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let table = notification.object as? NSTableView, let parent else { return }
            parent.onSelect(parent.rows.indices.contains(table.selectedRow) ? parent.rows[table.selectedRow].id : nil)
        }
    }
}

/// 提交列占用其余宽度。空间不足时依次隐藏时间和作者，保证说明可读。
private final class CommitScrollView: NSScrollView {
    override func layout() {
        super.layout()
        guard let table = documentView as? NSTableView, table.numberOfColumns == 3 else { return }
        let columns = table.tableColumns, width = contentSize.width
        columns[2].isHidden = width < 420
        columns[1].isHidden = width < 300
        let others = columns.dropFirst().filter { !$0.isHidden }.map { $0.width + table.intercellSpacing.width }.reduce(0, +)
        let subject = max(columns[0].minWidth, width - others - table.intercellSpacing.width)
        if abs(columns[0].width - subject) > 0.5 { columns[0].width = subject }
    }
}

final class CommitCell: NSTableCellView {
    private static let spacing: CGFloat = 12
    private static let maximumColumns = 14
    private static let colors: [NSColor] = [.systemBlue, .systemOrange, .systemGreen, .systemPurple, .systemPink, .systemTeal, .systemBrown, .systemIndigo]

    private var row: GitLogModel.Row?
    private var refs: [GitRef] = []
    private var isHead = false
    private var branch: String?

    override var isFlipped: Bool { true }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { needsDisplay = true } }

    func show(_ row: GitLogModel.Row, refs: [GitRef], isHead: Bool, branch: String?) {
        self.row = row
        self.refs = refs
        self.isHead = isHead
        self.branch = branch
        toolTip = row.commit.subject
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(((isHead ? ["当前提交"] : []) + refs.map(\.shortName) + [row.commit.subject]).joined(separator: "，"))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let isSelected = backgroundStyle == .emphasized
        var x: CGFloat = 4
        if let graph = row.graph {
            NSGraphicsContext.saveGraphicsState()
            let width = CGFloat(min(graph.width, Self.maximumColumns)) * Self.spacing
            NSRect(x: 0, y: 0, width: x + width, height: bounds.height).clip()
            func center(_ column: Int) -> CGFloat { 4 + CGFloat(column) * Self.spacing + Self.spacing / 2 }
            let middle = bounds.midY
            for line in graph.lines {
                let path = NSBezierPath()
                path.lineWidth = 1.5
                let top = line.half == .bottom ? middle : 0, bottom = line.half == .top ? middle : bounds.height
                let start = NSPoint(x: center(line.from), y: top), end = NSPoint(x: center(line.to), y: bottom)
                path.move(to: start)
                if start.x == end.x { path.line(to: end) } else {
                    path.curve(to: end, controlPoint1: NSPoint(x: start.x, y: (top + bottom) / 2), controlPoint2: NSPoint(x: end.x, y: (top + bottom) / 2))
                }
                (isSelected ? NSColor.white : Self.colors[line.color % Self.colors.count]).setStroke()
                path.stroke()
            }
            let radius: CGFloat = isHead ? 5 : 3.5
            let dot = NSBezierPath(ovalIn: NSRect(x: center(graph.column) - radius, y: middle - radius, width: radius * 2, height: radius * 2))
            (isSelected ? NSColor.white : Self.colors[graph.color % Self.colors.count]).setFill()
            dot.fill()
            NSGraphicsContext.restoreGraphicsState()
            x += width + 6
        }
        for ref in refs.prefix(4) {
            let isCurrent = ref.kind == .local && ref.shortName == branch
            let font = NSFont.systemFont(ofSize: 10, weight: isCurrent ? .semibold : .regular)
            let color: NSColor = isSelected ? .white : ref.kind == .tag ? .systemOrange : ref.kind == .remote ? .systemPurple : .systemGreen
            let text = NSAttributedString(string: ref.shortName, attributes: [.font: font, .foregroundColor: isSelected ? NSColor.white : NSColor.labelColor])
            let size = NSSize(width: min(text.size().width, 160), height: text.size().height)
            let frame = NSRect(x: x, y: bounds.midY - 7.5, width: size.width + 10, height: 15)
            guard frame.maxX < bounds.width - 40 else { break }
            let badge = NSBezierPath(roundedRect: frame, xRadius: 4, yRadius: 4)
            color.withAlphaComponent(0.2).setFill()
            badge.fill()
            text.draw(with: NSRect(x: x + 5, y: bounds.midY - size.height / 2, width: size.width, height: size.height),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            x = frame.maxX + 4
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let subject = NSAttributedString(string: row.commit.subject.isEmpty ? "（没有说明）" : row.commit.subject, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: isHead ? .semibold : .regular), .paragraphStyle: style,
            .foregroundColor: isSelected ? NSColor.white : NSColor.labelColor,
        ])
        let height = subject.size().height
        subject.draw(with: NSRect(x: x, y: bounds.midY - height / 2, width: max(0, bounds.width - x), height: height),
                     options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
