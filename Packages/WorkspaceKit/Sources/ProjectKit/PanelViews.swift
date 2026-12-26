import AppKit
import GitKit
import ReaderKit
import SwiftUI

struct DiffStateView: View {
    let state: DiffState
    let identity: String
    let emptyText: String
    let position: DiffPosition
    var onOpenLine: ((GitDiff.Line) -> Void)?
    var retry: () -> Void
    let loadAll: () -> Void

    var body: some View {
        switch state {
        case .empty: ContentUnavailableView(emptyText, systemImage: "doc.text.magnifyingglass").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loading:
            ZStack {
                if let label = position.progress { ProgressView(label).controlSize(.small) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: identity) { await position.waitForDiff() }
        case let .message(text):
            VStack(spacing: 10) {
                Text(text).multilineTextAlignment(.center)
                Button("重新读取差异", action: retry)
            }.padding(8).frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .text(content, _, isTruncated):
            GeometryReader { proxy in
                let wide = proxy.size.width >= 720
                let split = wide && position.prefersSplit
                let count = content.layout?.hunks.count ?? 0
                VStack(spacing: 0) {
                    if count > 1 || wide {
                        HStack(spacing: 8) {
                            if count > 1 {
                                Button("上一处改动", systemImage: "chevron.up") { position.moveHunk(-1) }
                                    .disabled(position.activeHunk == 0).help("上一处改动")
                                Text("\(position.activeHunk + 1) / \(count)").monospacedDigit().foregroundStyle(.secondary)
                                Button("下一处改动", systemImage: "chevron.down") { position.moveHunk(1) }
                                    .disabled(position.activeHunk + 1 >= count).help("下一处改动")
                            }
                            Spacer(minLength: 0)
                            if wide {
                                Picker("差异布局", selection: Bindable(position).prefersSplit) {
                                    Text("统一").tag(false)
                                    Text("左右对照").tag(true)
                                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                            }
                        }
                        .font(.callout).labelStyle(.iconOnly).buttonStyle(.borderless).controlSize(.small)
                        .padding(.horizontal, 12).frame(height: 30)
                        Divider()
                    }
                    if split, let columns = position.columns {
                        DiffColumns(columns: columns, identity: identity, position: position, open: onOpenLine)
                    } else {
                        CodeView(content: content, identity: identity, jump: position.jump,
                                 onScroll: position.scrolled, onOpenLine: onOpenLine)
                    }
                    if isTruncated {
                        Divider()
                        HStack {
                            if position.expanded {
                                Text("已达 64 MiB 或 12 万行上限，仅显示开头完整行")
                            } else {
                                Text("仅显示开头完整行")
                                Button("加载更多", action: loadAll)
                            }
                        }.foregroundStyle(.secondary).font(.callout).padding(6)
                    }
                }
                .task(id: split ? ObjectIdentifier(content) : nil) {
                    if split { await position.prepareColumns(content) }
                }
            }
        }
    }
}

private struct PathHeader: View {
    let change: GitFileChange
    let state: DiffState
    var area = false
    var panel: ProjectWindowModel?
    var versions: String
    var refreshing = false

    var body: some View {
        HStack(spacing: 8) {
            ChangeLetter(change: change)
            let path = change.originalPath.map { "\($0) → \(change.path)" } ?? change.path
            Text(path).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(path)
                .frame(minWidth: 24, alignment: .leading)
            Spacer(minLength: 0)
            Text(versions).foregroundStyle(.secondary).lineLimit(1).fixedSize().help(versions)
            if refreshing {
                Text("更新中").foregroundStyle(.secondary)
            } else if case let .text(_, summary, _) = state {
                Text(summary).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            if let panel {
                let title = "查看当前工作树文件"
                if let content = state.content, let line = content.firstAddition ?? content.firstRemoval {
                    let action = "查看\(line.new == nil ? "旧" : "新")版第 \(line.new ?? line.old ?? 1) 行"
                    Button(action, systemImage: "doc.text.magnifyingglass") {
                        panel.openReviewLine(line, in: change, content: content, historical: !area)
                    }
                    .help(action + "，点行号可指定版本和行")
                    .contextMenu {
                        Button(action) { panel.openReviewLine(line, in: change, content: content, historical: !area) }
                        Button(title) { panel.viewSource(change, historical: !area) }
                    }
                } else if change.kind != .deleted {
                    Button(title, systemImage: "doc.text.magnifyingglass") { panel.viewSource(change, historical: !area) }.help(title)
                }
            }
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
        .font(.callout).padding(.horizontal, 10).frame(minHeight: 32)
    }
}

/// 工作区中一个文件的变更。
public struct ChangeView: View {
    let model: ChangeViewerModel
    let actions: GitActions
    let openExternally: (String) -> Void

    public init(model: ChangeViewerModel, actions: GitActions, openExternally: @escaping (String) -> Void) {
        self.model = model
        self.actions = actions
        self.openExternally = openExternally
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let change = model.change {
                let versions = switch change.area {
                case .unstaged: "暂存区 → 工作区"
                case .staged: model.session.status?.head == nil ? "空树 → 暂存区" : "HEAD → 暂存区"
                case .untracked: "未跟踪 → 工作区"
                case .conflicted: "冲突"
                }
                PathHeader(change: change, state: model.state, area: true, panel: model.panel, versions: versions, refreshing: model.refreshing)
                Divider()
                if let conflict = model.conflict, change.area == .conflicted {
                    ConflictView(change: change, conflict: conflict, session: model.session, actions: actions) {
                        openExternally(model.session.absolutePath(change.path))
                    }
                } else {
                    DiffStateView(state: model.state, identity: "\(change.area)\(change.path)", emptyText: "没有内容",
                                  position: model.position, onOpenLine: lineAction(change),
                                  retry: { model.show(change) }) { model.loadAll() }
                }
            } else {
                ContentUnavailableView("没有选中的文件", systemImage: "plus.forwardslash.minus", description: Text("从列表中选择文件查看差异。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func lineAction(_ change: GitFileChange) -> ((GitDiff.Line) -> Void)? {
        guard let panel = model.panel, let content = model.state.content else { return nil }
        return { panel.openReviewLine($0, in: change, content: content, historical: false) }
    }
}

/// 冲突文件的双方版本与当前结果。
private struct ConflictView: View {
    let change: GitFileChange
    let conflict: ChangeViewerModel.Conflict
    let session: ProjectSession
    let actions: GitActions
    let openExternally: () -> Void

    var body: some View {
        let sides = GitText.sides(session.snapshot)
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(GitText.conflict(change.conflictCode)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    conflictActions
                }.fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(GitText.conflict(change.conflictCode)).foregroundStyle(.secondary)
                    conflictActions
                }
            }
            .font(.callout).controlSize(.small).padding(8)
            if let note = conflict.note {
                Label(note, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.primary).padding(.bottom, 6)
            }
            Divider()
            VSplitView {
                HSplitView {
                    side("左侧：\(sides.ours)", conflict.ours, missing: "此方没有该文件", .ours)
                    side("右侧：\(sides.theirs)", conflict.theirs, missing: "此方没有该文件", .theirs)
                }
                .frame(minHeight: 100)
                side("结果：工作树中的当前内容", conflict.result, missing: "工作树中没有该文件", nil).frame(minHeight: 100)
            }
        }
    }

    @ViewBuilder private var conflictActions: some View {
        Button("编辑结果", action: openExternally).help("用默认程序编辑，保存后标记为已解决")
        Button("重新生成…") { actions.restoreConflict(change) }.disabled(!session.isReady)
        Button("标记已解决…") { actions.markResolved(change) }.disabled(!session.isReady)
    }

    private func side(_ title: String, _ content: CodeContent?, missing: String, _ choice: GitConflictSide?) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.callout.weight(.medium)).lineLimit(2).truncationMode(.middle).help(title)
                Spacer(minLength: 0)
                if let choice {
                    Button("采用…") { actions.resolve(change, using: choice) }.controlSize(.small).disabled(!session.isReady)
                        .accessibilityLabel("整份采用" + title)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            Divider()
            if let content { CodeView(content: content, identity: "\(title)\(change.path)") } else {
                Text(conflict.note == nil ? missing : "无法显示").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 140, maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 只读文件视图。
public struct FileView: View {
    @Bindable var model: FileViewerModel
    var panel: ProjectWindowModel?
    /// 顶部显示的路径。为 nil 时只有 Markdown 文件才有顶部栏。
    var title: String?
    var toggleList: (() -> Void)?

    public init(model: FileViewerModel) { self.model = model }

    init(model: FileViewerModel, panel: ProjectWindowModel, title: String, toggleList: (() -> Void)?) {
        self.model = model
        self.panel = panel
        self.title = title
        self.toggleList = toggleList
    }

    public var body: some View {
        VStack(spacing: 0) {
            if title != nil || model.markdown != nil {
                bar
                Divider()
            }
            Group {
                switch model.state {
                case .loading: ProgressView("正在读取文件").controlSize(.small)
                case let .message(text):
                    VStack(spacing: 10) {
                        Text(text).multilineTextAlignment(.center)
                        Button("重新读取") { model.retry() }
                    }.padding(8)
                case let .text(content, isTruncated):
                    VStack(spacing: 0) {
                        if let markdown = model.markdown {
                            MarkdownPane(content: content, source: markdown, mode: model.mode, identity: model.path,
                                         resources: model.resources, jump: model.jump, onLink: { model.follow($0) }, onScroll: model.scrolled)
                        } else {
                            CodeView(content: content, identity: model.path, jump: model.jump, onScroll: model.scrolled)
                        }
                        if isTruncated {
                            Divider()
                            Text("文件较大，只显示前 10 MiB").font(.callout).foregroundStyle(.secondary).padding(6)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var bar: some View {
        HStack(spacing: 6) {
            if let toggleList { ListToggle(action: toggleList) }
            if let panel, let title {
                if model.isPreview {
                    Text("预览").foregroundStyle(.secondary)
                    Text(title).lineLimit(1).truncationMode(.head).help(model.path)
                    Spacer(minLength: 0)
                    Button("打开") { panel.showFile(model.path) }
                    Button("取消预览", systemImage: "xmark") { panel.cancelPreview() }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("取消预览（Esc）")
                } else {
                    HistoryButtons(model: panel)
                    FilePath(model: panel, path: model.path, title: title)
                    Spacer(minLength: 0)
                    Menu {
                        FileActions(model: panel, path: model.path)
                    } label: { Label("文件操作", systemImage: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("文件操作与 Git 变更")
                }
            }
            if let markdown = model.markdown, !model.isPreview {
                markdownControls(markdown)
            }
        }
        .font(.callout)
        .controlSize(.small)
        .frame(minHeight: 20)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    private func markdownControls(_ markdown: MarkdownSource) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                Menu {
                    ForEach(Array(markdown.headings.prefix(300).enumerated()), id: \.offset) { _, heading in
                        Button(String(repeating: "    ", count: heading.level - 1) + (heading.title.isEmpty ? "（无标题）" : String(heading.title.prefix(60)))) {
                            model.jump(to: heading)
                        }
                    }
                } label: { Label("目录", systemImage: "list.bullet.indent") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(markdown.headings.isEmpty)
                Picker("显示方式", selection: $model.mode) {
                    ForEach(MarkdownMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }.fixedSize()
            Menu {
                Picker("显示方式", selection: $model.mode) {
                    ForEach(MarkdownMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Divider()
                ForEach(Array(markdown.headings.prefix(300).enumerated()), id: \.offset) { _, heading in
                    Button(String(heading.title.prefix(60))) { model.jump(to: heading) }
                }
            } label: { Label("显示方式和目录", systemImage: "list.bullet.indent") }
            .menuStyle(.borderlessButton).fixedSize().help("显示方式和目录")
        }
    }
}

/// 窄窗口中展开或收起列表。
struct ListToggle: View {
    let action: () -> Void

    var body: some View {
        Button("显示或隐藏列表", systemImage: "sidebar.left", action: action).labelStyle(.iconOnly).buttonStyle(.borderless).help("显示或隐藏列表")
    }
}

/// Git 日志：分支、提交列表、详情和差异。窄窗先收起分支，再把详情移到列表下方。
public struct GitLogView: View {
    @Bindable var model: GitLogModel

    public init(model: GitLogModel) { self.model = model }

    public var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                filters(isNarrow: geometry.size.width < 560)
                Divider()
                content(width: geometry.size.width)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { model.reload() }
        .onChange(of: model.session.snapshot) { model.reload() }
        .onChange(of: model.session.isLoaded) { model.reload() }
        // 输入时稍等片刻，避免每个字都查询一遍历史。
        .onChange(of: model.query) { old, new in model.reload(delay: old.scope == new.scope ? .milliseconds(300) : .zero) }
    }

    private var snapshot: GitSnapshot { model.session.snapshot }

    private func filters(isNarrow: Bool) -> some View {
        HStack(spacing: 8) {
            Menu {
                Button("全部分支") { model.query.scope = .all }
                Button("当前分支") { model.query.scope = .head }
                Divider()
                ForEach(snapshot.refs(.local)) { ref in Button(ref.shortName) { model.query.scope = .ref(ref.name) } }
                Menu("远程") { ForEach(snapshot.refs(.remote)) { ref in Button(ref.shortName) { model.query.scope = .ref(ref.name) } } }
            } label: { Text(scopeName).lineLimit(1).truncationMode(.middle) }
                .frame(maxWidth: 160).fixedSize()
            TextField("筛选", text: $model.query.text, prompt: Text("说明或提交编号")).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
            TextField("作者", text: $model.query.author, prompt: Text("作者")).textFieldStyle(.roundedBorder).frame(maxWidth: isNarrow ? 90 : 140)
            Spacer(minLength: 0)
            if model.isLoading { ProgressView("正在读取提交").labelsHidden().controlSize(.small) }
            if let problem = model.problem ?? model.session.problem {
                Button(action: model.retry) { Image(systemName: "arrow.clockwise") }
                .accessibilityLabel("重新读取提交").help("重新读取提交")
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.primary).lineLimit(1).help(problem)
            }
        }
        .labelsHidden().controlSize(.small).padding(.horizontal, 10).padding(.vertical, 6)
    }

    private var scopeName: String {
        switch model.query.scope {
        case .all: "全部分支"
        case .head: "当前分支"
        case let .ref(name): snapshot.refs.first { $0.name == name }?.shortName ?? "分支已删除"
        }
    }

    @ViewBuilder private func content(width: CGFloat) -> some View {
        VSplitView {
            Group {
                if width >= 620 {
                    HSplitView {
                        if width >= 900 { branches.frame(minWidth: 130, idealWidth: 170, maxWidth: 260) }
                        log.frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity).layoutPriority(1)
                        if model.selection != nil { details.frame(minWidth: 200, idealWidth: 260, maxWidth: 420) }
                    }
                } else {
                    VSplitView {
                        log.frame(minHeight: 90, maxHeight: .infinity)
                        if model.selection != nil { details.frame(minHeight: 80, idealHeight: 140) }
                    }
                }
            }
            .frame(minHeight: 140)
            if let file = model.file {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        let from = model.parent.map { String($0.prefix(8)) } ?? "空树"
                        let to = String((model.selection ?? "").prefix(8))
                        PathHeader(change: file, state: model.diff, panel: model.panel, versions: "\(from) → \(to)")
                        Button("关闭差异", systemImage: "xmark") { model.select(nil as GitFileChange?) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).padding(.trailing, 10)
                    }
                    Divider()
                    DiffStateView(state: model.diff, identity: "\(model.selection ?? "")\(model.parent ?? "")\(file.path)", emptyText: "没有内容",
                                  position: model.position, onOpenLine: historicalLine(file), retry: { model.select(file) }) {
                        model.select(file, limit: 64 << 20)
                    }
                }
                .frame(minHeight: 120, idealHeight: 260)
            }
        }
    }

    private func historicalLine(_ file: GitFileChange) -> ((GitDiff.Line) -> Void)? {
        guard let panel = model.panel, let content = model.diff.content else { return nil }
        return { panel.openReviewLine($0, in: file, content: content, historical: true) }
    }

    private var branches: some View {
        List(selection: Binding<GitLogQuery.Scope?>(get: { model.query.scope }, set: { if let scope = $0 { model.query.scope = scope } })) {
            Text("全部分支").tag(GitLogQuery.Scope.all).listRowSeparator(.hidden)
            Text("当前分支").tag(GitLogQuery.Scope.head).listRowSeparator(.hidden)
            ForEach([(GitRef.Kind.local, "本地"), (.remote, "远程"), (.tag, "标签")], id: \.1) { kind, title in
                let refs = snapshot.refs(kind)
                if !refs.isEmpty {
                    Section(title) {
                        ForEach(refs) { ref in
                            Text(ref.shortName).fontWeight(kind == .local && ref.shortName == snapshot.branch ? .semibold : .regular)
                                .lineLimit(1).truncationMode(.middle).help(ref.shortName).tag(GitLogQuery.Scope.ref(ref.name)).listRowSeparator(.hidden)
                        }
                    }
                }
            }
        }
        .listStyle(.inset).environment(\.defaultMinListRowHeight, 20)
    }

    @ViewBuilder private var log: some View {
        if model.rows.isEmpty, !model.isLoading, model.session.isLoaded {
            let issue = model.problem ?? model.session.problem
            let filtered = model.query.isFiltered || model.query.scope != .all
            ContentUnavailableView {
                Label(issue ?? (filtered ? "没有匹配的提交" : "还没有提交"), systemImage: issue == nil ? "clock" : "exclamationmark.triangle")
            } actions: {
                if filtered { Button("清除筛选") { model.query = GitLogQuery() } }
                if issue != nil {
                    Button("重试", action: model.retry)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            CommitTable(rows: model.rows, refs: Dictionary(grouping: snapshot.refs, by: \.commit), head: snapshot.head, branch: snapshot.branch,
                        selection: model.selection, onSelect: { model.select($0 as String?) }, onReachEnd: { model.loadMore() })
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let details = model.details {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(details.message).fixedSize(horizontal: false, vertical: true)
                        Group {
                            Text(details.commit.id).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Text("\(details.commit.author) <\(details.commit.email)>，\(GitText.time(details.commit.date))")
                            if details.committer != details.commit.author {
                                Text("由 \(details.committer) 提交于 \(GitText.time(details.commitDate))")
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }
                .frame(maxHeight: 130).fixedSize(horizontal: false, vertical: true)
                if details.commit.parents.count > 1 {
                    Picker("对比", selection: Binding(get: { model.parent ?? "" }, set: { model.compare(with: $0) })) {
                        ForEach(Array(details.commit.parents.enumerated()), id: \.element) { index, parent in
                            Text("父提交 \(index + 1)　\(parent.prefix(8))").tag(parent)
                        }
                    }
                    .controlSize(.small).padding(.horizontal, 10).padding(.bottom, 6)
                }
            }
            Divider()
            List(selection: Binding<GitFileChange.ID?>(get: { model.file?.id }, set: { id in model.select(model.files.first { $0.id == id }) })) {
                ForEach(model.files) { file in
                    HStack(spacing: 6) {
                        ChangeLetter(change: file)
                        Text((file.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                        Text((file.path as NSString).deletingLastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                    .help(file.originalPath.map { "\($0) → \(file.path)" } ?? file.path)
                    .tag(file.id).listRowSeparator(.hidden)
                }
            }
            .listStyle(.inset).environment(\.defaultMinListRowHeight, 20)
        }
    }
}
