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
            .font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(.primary)
            .frame(width: 16, height: 17).background(color.opacity(0.15), in: .rect(cornerRadius: 4))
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
            OperationBanner(model: model, session: session, actions: actions)
            VStack(spacing: 0) {
                ChangeList(model: model, session: session, actions: actions)
            }.frame(maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor))
            Divider()
            if let notice = session.notice { NoticeView(notice: notice) { session.notice = nil }.padding(10) }
            if session.snapshot.operation == nil {
                let count = Set(session.commit.selection.map(\.path)).count
                if model.showsCommitForm {
                    Button("收起提交表单", systemImage: "chevron.down") { model.showsCommitForm = false }
                        .buttonStyle(.borderless).padding(.top, 8)
                    ScrollView { CommitForm(session: session, commit: session.commit, actions: actions) }
                        .frame(maxHeight: 218)
                } else {
                    if !session.commit.combinedPaths.isEmpty {
                        Label("工作区版本包含已暂存的改动", systemImage: "info.circle")
                            .font(.callout).foregroundStyle(Color.primary.opacity(0.82)).padding(.horizontal, 10).padding(.top, 8)
                    }
                    Button { model.showsCommitForm = true } label: {
                        Text("准备提交（\(count) 个文件）…").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large).padding(12)
                    .help("展开提交消息和操作，勾选的文件计入本次提交")
                }
            }
        }
    }
}

struct OperationBanner: View {
    let model: ProjectWindowModel
    let session: ProjectSession
    let actions: GitActions

    var body: some View {
        if let operation = session.snapshot.operation, let title = GitText.operation(session.snapshot) {
            let remaining = session.status?.changes(in: .conflicted) ?? []
            let known = session.status?.isTruncated == false && session.problem == nil
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: "arrow.triangle.merge").font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                if !known {
                    Button("刷新仓库后核对冲突") { session.refresh() }
                } else if let first = remaining.first {
                    Button("查看剩余 \(remaining.count) 个冲突", systemImage: "list.bullet") {
                        model.changeFilter = ""
                        model.show(first)
                    }.buttonStyle(.borderless)
                    Text("逐个采用一方，或编辑并保存结果后标记已解决。").font(.callout).foregroundStyle(Color.primary.opacity(0.82))
                } else {
                    Text("没有未解决的冲突，核对暂存结果后继续。").font(.callout).foregroundStyle(Color.primary.opacity(0.82))
                }
                HStack {
                    Button("继续…") { actions.continueOperation() }.buttonStyle(.borderedProminent).disabled(!known || !remaining.isEmpty)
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
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
                    TextField("筛选变更路径", text: $model.changeFilter)
                        .textFieldStyle(.plain)
                        .onSubmit { if let first = model.adjacentChange(1) { model.show(first) } }
                    if !model.changeFilter.isEmpty {
                        Button("清除筛选", systemImage: "xmark.circle.fill") { model.changeFilter = "" }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                .padding(.horizontal, 12).frame(height: 34)
                Divider()
                let groups = ProjectWindowModel.reviewOrder.map { model.visibleChanges(in: $0, status: status) }
                ScrollViewReader { proxy in
                    List(selection: Binding(get: { model.selectedChange }, set: { id in
                        if let change = status.changes.first(where: { $0.id == id }) { model.show(change) }
                    })) {
                        if groups.allSatisfy(\.isEmpty) {
                            Text("没有匹配的路径，请修改筛选").foregroundStyle(.secondary)
                        }
                        ForEach(groups.indices, id: \.self) { index in
                            let area = ProjectWindowModel.reviewOrder[index]
                            let changes = groups[index]
                            if !changes.isEmpty {
                                Section {
                                    ForEach(changes) { row($0).tag($0.id).listRowSeparator(.hidden) }
                                } header: {
                                    header(area, changes)
                                }
                            }
                        }
                        if status.isTruncated { Text("变更过多，只显示一部分").foregroundStyle(.primary) }
                    }
                    .listStyle(.inset).scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, 22)
                    .contextMenu(forSelectionType: GitFileChange.ID.self) { ids in
                        menu(status.changes.filter { ids.contains($0.id) })
                    }
                    .onChange(of: model.selectedChange, initial: true) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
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
                .labelStyle(.iconOnly).buttonStyle(.plain).disabled(!session.isReady).help("只更改本组当前显示的提交勾选")
            }
            Text("\(GitText.name(area)) \(changes.count)")
        }
    }

    private func row(_ change: GitFileChange) -> some View {
        HStack(spacing: 6) {
            if change.area != .conflicted, !isLocked {
                Toggle("提交 \(change.path)", isOn: Binding(
                    get: { session.commit.selection.contains(change.id) }, set: { session.commit.set(change, selected: $0) }))
                    .toggleStyle(.checkbox).labelsHidden().disabled(!session.isReady)
                    .help("加入或移出本次提交，不修改暂存区")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text((change.path as NSString).lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                let directory = (change.path as NSString).deletingLastPathComponent
                if session.commit.partiallyStaged.contains(change.path), change.area == .unstaged {
                    Text(session.commit.selection.contains(change.id) ? "含已暂存部分" : "勾选会包含已暂存部分")
                        .font(.callout).foregroundStyle(Color.primary.opacity(0.82))
                }
                if !directory.isEmpty { Text(directory).font(.callout).foregroundStyle(Color.primary.opacity(0.82)).lineLimit(1).truncationMode(.head) }
            }.padding(.vertical, 4).layoutPriority(1)
            Spacer(minLength: 0)
            ChangeLetter(change: change)
        }
        .overlay(alignment: .leading) {
            if model.selectedChange == change.id { Capsule().fill(.tint).frame(width: 3).offset(x: -7) }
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
                .lineLimit(2...6).textFieldStyle(.roundedBorder).labelsHidden().disabled(!session.isReady)
            Text(summary).font(.callout).foregroundStyle(Color.primary.opacity(0.82)).fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack { buttons }.fixedSize()
                VStack(alignment: .leading) { buttons }
            }
            .disabled(!actions.canCommit)
        }
        .padding(10)
    }

    @ViewBuilder private var buttons: some View {
        Button("本地提交…") { actions.commit() }.buttonStyle(.borderedProminent)
        Button("提交并推送…") { actions.commitAndPush() }.disabled(session.snapshot.remotes.isEmpty || session.snapshot.branch == nil)
    }

    private var summary: String {
        let count = Set(commit.selection.map(\.path)).count
        guard count > 0 else { return "勾选要提交的文件" }
        var text = "将提交 \(count) 个文件到 \(session.snapshot.branch ?? "当前提交（不在分支上）")"
        if !commit.combinedPaths.isEmpty { text += "。\(commit.combinedPaths.count) 个工作区版本包含已暂存部分" }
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
                Label(notice.title, systemImage: symbol).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("关闭提示", systemImage: "xmark", action: dismiss).labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            if let details = notice.details {
                ScrollView {
                    Text(details).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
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
}
