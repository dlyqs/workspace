import AppKit
import GitKit
import SwiftUI

/// 项目目录。展开状态由同一项目的各窗口共用，选中状态各自独立。
struct FileTreeView: View {
    @Bindable var model: ProjectWindowModel
    private var session: ProjectSession { model.session }
    private var tree: FileTreeModel { model.session.tree }

    var body: some View {
        let changes = changedPaths
        if tree.isUnreadable {
            ContentUnavailableView("无法读取文件夹", systemImage: "folder.badge.questionmark", description: Text("它可能已被移走，或没有访问权限。"))
        } else {
            ScrollViewReader { proxy in
                List(tree.rows, selection: selection) { row in
                    FileRow(row: row, change: changes[row.id]) { tree.toggle(row.id) }
                        .contentShape(.rect)
                        .simultaneousGesture(TapGesture().onEnded {
                            if !row.entry.isDirectory { model.showFile(row.id) }
                        })
                        .tag(row.id)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 0, leading: CGFloat(row.depth) * 14 + 4, bottom: 0, trailing: 8))
                }
                .listStyle(.inset).scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 22)
                .contextMenu(forSelectionType: String.self) { paths in
                    if let path = paths.first { menu(path) }
                } primaryAction: { paths in
                    if let path = paths.first { open(path) }
                }
                .onKeyPress(.return) { model.confirmTreeSelection(); return .handled }
                .onKeyPress(.escape) {
                    guard model.preview != nil else { return .ignored }
                    model.cancelPreview()
                    return .handled
                }
                .onChange(of: model.revealed, initial: true) { _, path in
                    guard let path else { return }
                    proxy.scrollTo(path)
                    model.revealed = nil
                }
            }
        }
    }

    // 只观察列表发起的选择。定位目录和历史回放直接设置模型，不会再打开一次。
    private var selection: Binding<String?> {
        Binding(get: { model.treeSelection }, set: { path in
            guard let path, let row = tree.rows.first(where: { $0.id == path }) else { return }
            if row.entry.isDirectory {
                model.cancelPreview()
                model.treeSelection = path
            } else if path != model.file {
                model.previewFile(path)
            } else {
                model.cancelPreview()
                model.treeSelection = path
            }
        })
    }

    private func open(_ path: String) {
        guard let row = tree.rows.first(where: { $0.id == path }) else { return }
        if row.entry.isDirectory { tree.toggle(path) } else { model.showFile(path) }
    }

    @ViewBuilder private func menu(_ path: String) -> some View {
        let isDirectory = tree.rows.first { $0.id == path }?.entry.isDirectory ?? false
        if !isDirectory {
            Button("打开") { model.showFile(path) }
            Button("在新面板打开") { model.openInNewWindow(path) }
            Button("用默认程序打开") { model.openExternally(path) }
        }
        Button("在此处打开终端") { model.host.openTerminal(isDirectory ? path : (path as NSString).deletingLastPathComponent) }
        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        PathCommands(path: path, model: model)
    }

    private var changedPaths: [String: GitFileChange] {
        guard let status = session.status else { return [:] }
        return Dictionary(status.changes.map { (session.absolutePath($0.path), $0) }, uniquingKeysWith: { first, _ in first })
    }
}

private struct FileRow: View {
    let row: FileTreeModel.Row
    let change: GitFileChange?
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            if row.entry.isDirectory {
                Button(row.isExpanded ? "收起" : "展开", systemImage: "chevron.right", action: toggle)
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(row.isExpanded ? 90 : 0)).frame(width: 12, height: 18)
            } else {
                Spacer().frame(width: 12)
            }
            Image(systemName: row.entry.isLink ? "arrow.up.right.square" : row.entry.isDirectory ? "folder" : "doc.text")
                .foregroundStyle(.secondary).frame(width: 16)
            Text(row.entry.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if let change { ChangeLetter(change: change) }
        }
        .help(row.entry.name)
    }
}

struct ChangeLetter: View {
    let change: GitFileChange

    var body: some View {
        Text(GitText.letter(change))
            .font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(color)
            .help(change.area == .untracked ? "未跟踪" : GitText.name(change.kind))
            .accessibilityLabel(change.area == .untracked ? "未跟踪" : GitText.name(change.kind))
    }

    private var color: Color {
        if change.area == .untracked { return .secondary }
        return switch change.kind {
        case .added, .copied: .green
        case .deleted, .conflicted: .red
        case .renamed: .purple
        case .modified, .typeChanged: .blue
        }
    }
}

/// 变更列表与提交。
struct CommitPane: View {
    let model: ProjectWindowModel

    var body: some View {
        let session = model.session, actions = model.actions
        VStack(spacing: 0) {
            OperationBanner(session: session, actions: actions)
            ChangeList(model: model, session: session, actions: actions)
            Divider()
            if let notice = session.notice { NoticeView(notice: notice) { session.notice = nil }.padding(10) }
            if session.snapshot.operation == nil { CommitForm(session: session, commit: session.commit, actions: actions) }
        }
    }
}

struct OperationBanner: View {
    let session: ProjectSession
    let actions: GitActions

    var body: some View {
        if let operation = session.snapshot.operation, let title = GitText.operation(session.snapshot) {
            let conflicts = session.status?.changes(in: .conflicted).count ?? 0
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: "arrow.triangle.merge").font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                Text(conflicts > 0 ? "还有 \(conflicts) 个文件需要解决冲突" : "冲突已全部解决，可以继续").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("继续") { actions.continueOperation() }.buttonStyle(.borderedProminent).disabled(conflicts > 0)
                    if operation.kind != .merge { Button("跳过") { actions.skipCommit() } }
                    Button("中止") { actions.abortOperation() }
                }
                .controlSize(.small).disabled(!session.isReady)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.orange.opacity(0.12))
        }
    }
}

private struct ChangeList: View {
    @Bindable var model: ProjectWindowModel
    let session: ProjectSession
    let actions: GitActions

    var body: some View {
        if let status = session.status {
            if status.changes.isEmpty {
                ContentUnavailableView("没有变更", systemImage: "checkmark.circle").frame(maxHeight: .infinity)
            } else {
                List(selection: Binding(get: { model.selectedChange }, set: { id in
                    if let change = status.changes.first(where: { $0.id == id }) { model.show(change) }
                })) {
                    ForEach(GitFileChange.Area.allCases, id: \.self) { area in
                        let changes = status.changes(in: area)
                        if !changes.isEmpty {
                            Section {
                                ForEach(changes) { row($0).tag($0.id).listRowSeparator(.hidden) }
                            } header: {
                                header(area, changes)
                            }
                        }
                    }
                    if status.isTruncated { Text("变更过多，只显示一部分").foregroundStyle(.secondary) }
                }
                .listStyle(.inset).scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 22)
                .contextMenu(forSelectionType: GitFileChange.ID.self) { ids in
                    menu(status.changes.filter { ids.contains($0.id) })
                }
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var isLocked: Bool { session.snapshot.operation != nil }

    @ViewBuilder private func header(_ area: GitFileChange.Area, _ changes: [GitFileChange]) -> some View {
        let selected = changes.count { session.commit.selection.contains($0.id) }
        HStack(spacing: 6) {
            if area != .conflicted, !isLocked {
                Button(selected == changes.count ? "取消全选" : "全选",
                       systemImage: selected == 0 ? "square" : selected == changes.count ? "checkmark.square.fill" : "minus.square.fill") {
                    let value = selected < changes.count
                    changes.forEach { session.commit.set($0, selected: value) }
                }
                .labelStyle(.iconOnly).buttonStyle(.plain)
            }
            Text("\(GitText.name(area)) \(changes.count)")
        }
    }

    private func row(_ change: GitFileChange) -> some View {
        HStack(spacing: 6) {
            if change.area != .conflicted, !isLocked {
                Toggle("提交 \(change.path)", isOn: Binding(
                    get: { session.commit.selection.contains(change.id) }, set: { session.commit.set(change, selected: $0) }))
                    .toggleStyle(.checkbox).labelsHidden()
            }
            Text((change.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            Text((change.path as NSString).deletingLastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
            ChangeLetter(change: change)
        }
        .help(change.originalPath.map { "\($0) → \(change.path)" } ?? change.path)
    }

    @ViewBuilder private func menu(_ changes: [GitFileChange]) -> some View {
        if let change = changes.first {
            Group {
                switch change.area {
                case .conflicted: ConflictMenu(change: change, model: model, session: session, actions: actions)
                case .staged: Button("取消暂存") { actions.unstage(changes) }
                case .unstaged, .untracked: Button("暂存") { actions.stage(changes) }
                }
            }
            .disabled(!session.isReady)
            Divider()
            Button("查看当前工作树文件") { model.viewSource(change) }
            Button("用默认程序打开") { model.openExternally(session.absolutePath(change.path)) }
        }
    }
}

private struct ConflictMenu: View {
    let change: GitFileChange
    let model: ProjectWindowModel
    let session: ProjectSession
    let actions: GitActions

    var body: some View {
        let sides = GitText.sides(session.snapshot)
        Button("采用 \(sides.ours)") { actions.resolve(change, using: .ours) }
        Button("采用 \(sides.theirs)") { actions.resolve(change, using: .theirs) }
        Button("标记为已解决") { actions.markResolved(change) }
        Button("重新生成冲突内容") { actions.restoreConflict(change) }
    }
}

private struct CommitForm: View {
    let session: ProjectSession
    @Bindable var commit: CommitModel
    let actions: GitActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("提交消息", text: $commit.message, prompt: Text("提交消息"), axis: .vertical)
                .lineLimit(3...8).textFieldStyle(.roundedBorder).labelsHidden()
            Text(summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("提交") { actions.commit() }.buttonStyle(.borderedProminent)
                Button("提交并推送") { actions.commitAndPush() }.disabled(session.snapshot.remotes.isEmpty || session.snapshot.branch == nil)
            }
            .disabled(!actions.canCommit)
        }
        .padding(10)
    }

    private var summary: String {
        let count = Set(commit.selection.map(\.path)).count
        guard count > 0 else { return "勾选要提交的文件" }
        var text = "将提交 \(count) 个文件到 \(session.snapshot.branch ?? "当前提交（不在分支上）")"
        if let first = commit.partialPaths.first {
            let others = commit.partialPaths.count - 1
            text += "。\((first as NSString).lastPathComponent)\(others > 0 ? " 等 \(others + 1) 个文件" : "")只提交已暂存的部分"
        }
        return text
    }
}

public struct NoticeView: View {
    let notice: ProjectNotice
    let dismiss: () -> Void

    public init(notice: ProjectNotice, dismiss: @escaping () -> Void) {
        self.notice = notice
        self.dismiss = dismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label(notice.title, systemImage: symbol).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("关闭提示", systemImage: "xmark", action: dismiss).labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            if let details = notice.details {
                ScrollView {
                    Text(details).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 90)
            }
            if let recovery = notice.recovery {
                Button(recovery.title) { recovery.perform() }.controlSize(.small)
            }
        }
        .font(.callout)
    }

    private var symbol: String {
        switch notice.level {
        case .success: "checkmark.circle"
        case .attention: "exclamationmark.circle.fill"
        case .problem: "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch notice.level {
        case .success: .secondary
        case .attention: .orange
        case .problem: .red
        }
    }
}
