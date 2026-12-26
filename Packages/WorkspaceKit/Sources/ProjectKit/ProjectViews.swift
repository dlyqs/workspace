import GitKit
import SwiftUI
import WorkspaceCore

/// 左侧列表、右侧内容。窄窗口中列表收起，展开时浮在内容之上。
private struct ListAndDetail<List: View, Detail: View>: View {
    static var narrowWidth: CGFloat { 520 }

    let state: ProjectWindowModel.ListState
    let width: CGFloat
    var previewing = false
    @ViewBuilder let list: List
    @ViewBuilder let detail: Detail

    var body: some View {
        let isNarrow = width < Self.narrowWidth
        let besidePreview = isNarrow && state.isOpen && previewing
        let overlayWidth = besidePreview ? min(200, width * 0.42) : min(260, max(120, width - 48))
        HStack(spacing: 0) {
            if !isNarrow {
                list.frame(width: listWidth)
                Divider()
                    .overlay { Color.clear.frame(width: 8).contentShape(.rect).pointerStyle(.columnResize).gesture(resize) }
                    .zIndex(1)
            }
            // 内容始终在同一位置，跨过宽度界限时不会重建。
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.leading, besidePreview ? overlayWidth + 1 : 0)
        }
        .overlay(alignment: .leading) {
            if isNarrow, state.isOpen {
                HStack(spacing: 0) {
                    list.frame(width: overlayWidth).background(Color(nsColor: .controlBackgroundColor))
                    Divider()
                    if !besidePreview {
                        Color.black.opacity(0.08).contentShape(.rect).onTapGesture { state.isOpen = false }
                    }
                }
            }
        }
    }

    private var listWidth: CGFloat { min(max(state.width, 150), width * 0.6) }
    private var resize: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("project")).onChanged { state.width = $0.location.x }
    }
}

/// 项目窗口的文件视图。
public struct ProjectFilesView: View {
    let model: ProjectWindowModel

    public init(model: ProjectWindowModel) { self.model = model }

    public var body: some View {
        GeometryReader { geometry in
            let isNarrow = geometry.size.width < 520
            ListAndDetail(state: model.fileList, width: geometry.size.width, previewing: model.preview != nil) {
                FileTreeView(model: model)
            } detail: {
                if let viewer = model.preview ?? model.viewer {
                    FileView(model: viewer, panel: model, title: title(viewer.path), toggleList: isNarrow ? { model.fileList.isOpen.toggle() } : nil)
                } else {
                    ContentUnavailableView {
                        Label("没有打开的文件", systemImage: "doc.text")
                    } description: {
                        Text("从目录中选择文件，或按 ⌥⌘O 查找。")
                    } actions: {
                        if isNarrow { Button("显示目录") { model.fileList.isOpen = true } }
                    }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let search = model.textSearch { TextNavigation(search: search) }
        }
        .coordinateSpace(.named("project"))
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .bottom) { if model.view == .files { NavigationNotice(history: model.history) } }
        .onChange(of: model.fileList.isOpen) { _, open in
            if !open { model.cancelPreview() }
        }
    }

    private func title(_ path: String) -> String {
        path.hasPrefix(model.session.path + "/") ? String(path.dropFirst(model.session.path.count + 1)) : path
    }
}

/// 回车定位后，命中列表仍可在当前文件区内往返。关闭即清理本次查询。
private struct TextNavigation: View {
    let search: TextSearch

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button("查看正文查找结果", systemImage: "text.magnifyingglass") { search.showResults?() }
                    .help("查看正文查找结果（⇧⌘F）")
                Text(search.notice ?? search.query.term).lineLimit(1).truncationMode(.middle)
                    .help(search.notice ?? search.query.term)
                Spacer(minLength: 0)
                Text("\(search.position + 1)/\(search.results.count)" + (search.hasMore ? "+" : ""))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                step(-1, "上一个命中", "chevron.up")
                step(1, "下一个命中", "chevron.down")
                Button("关闭正文查找", systemImage: "xmark") { search.dismiss?() }.help("关闭正文查找")
            }
            .controlSize(.small).font(.callout).buttonStyle(.borderless).labelStyle(.iconOnly)
            .padding(.horizontal, 8).padding(.vertical, 5)
            Divider()
        }.background(Color(nsColor: .controlBackgroundColor))
    }

    private func step(_ delta: Int, _ title: String, _ symbol: String) -> some View {
        Button(title, systemImage: symbol) {
            search.move(delta)
            search.openSelected?()
        }.disabled(!search.results.indices.contains(search.position + delta)).help(title)
    }
}

private struct NavigationNotice: View {
    let history: ReadingHistory

    var body: some View {
        if let notice = history.notice {
            HStack {
                Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true)
                Button("关闭提示", systemImage: "xmark") { history.notice = nil }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            .padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).padding(8)
        }
    }
}

/// 项目窗口的 Git 视图，分为变更和日志。
public struct ProjectGitView: View {
    let model: ProjectWindowModel

    public init(model: ProjectWindowModel) { self.model = model }

    public var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                GitBar(model: model, width: geometry.size.width)
                Divider()
                content(width: geometry.size.width).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .coordinateSpace(.named("project"))
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .bottom) { if model.view == .git { NavigationNotice(history: model.history) } }
    }

    @ViewBuilder private func content(width: CGFloat) -> some View {
        let session = model.session
        if session.repository == nil {
            if session.isLoaded {
                ContentUnavailableView {
                    Label("Git 仓库不可用", systemImage: "point.3.connected.trianglepath.dotted")
                } description: {
                    Text(session.problem ?? "请检查项目目录和 Git 配置。")
                } actions: { Button("重新检查") { session.refresh() } }
            } else { ProgressView("正在检查 Git 仓库").controlSize(.small) }
        } else if model.section == .log {
            GitLogView(model: model.log)
        } else if !session.isTrusted {
            ContentUnavailableView {
                Label("尚未信任此项目", systemImage: "lock.shield")
            } description: {
                Text("可以浏览文件、日志和分支。信任后才能查看变更和执行 Git 操作。")
            } actions: {
                Button("信任此项目") { model.actions.requestTrust() }
            }
        } else {
            ListAndDetail(state: model.gitList, width: width) {
                CommitPane(model: model)
            } detail: {
                if width < 520, model.changes.change == nil {
                    ContentUnavailableView {
                        Label("没有选中的文件", systemImage: "plus.forwardslash.minus")
                    } actions: { Button("显示变更列表") { model.gitList.isOpen = true } }
                } else {
                    ChangeView(model: model.changes, actions: model.actions, openExternally: model.host.openExternally)
                }
            }
        }
    }
}

/// Git 视图顶部：变更与日志切换、分支、同步和进行中的操作。
private struct GitBar: View {
    @Bindable var model: ProjectWindowModel
    let width: CGFloat

    var body: some View {
        let session = model.session
        HStack(spacing: 8) {
            if width < 520, model.section == .changes, session.isTrusted { ListToggle { model.gitList.isOpen.toggle() } }
            Picker("Git 视图", selection: Binding(get: { model.section }, set: { model.show($0) })) {
                Text("变更").tag(GitSection.changes)
                Text("日志").tag(GitSection.log)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if width < 520, model.section == .changes, session.isTrusted {
                HStack(spacing: 4) {
                    adjacent(-1, "上一个变更", "chevron.up")
                    adjacent(1, "下一个变更", "chevron.down")
                }
            }
            Spacer(minLength: 0)
            if let title = session.activity {
                ProgressView().controlSize(.small)
                Text(title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Button("取消", systemImage: "xmark.circle") { session.cancelOperation() }.labelStyle(.iconOnly).buttonStyle(.borderless).help("取消")
            }
            // 标题栏在此宽度下不显示分支。
            if !model.isSideBySide, (380..<540).contains(width), let branch = model.branch {
                Button { model.showsBranches.toggle() } label: {
                    Label(branch, systemImage: "arrow.triangle.branch").labelStyle(.titleAndIcon).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: 130).help("分支：\(branch)")
                .popover(isPresented: $model.showsBranches, arrowEdge: .bottom) { BranchMenu(model: model) { model.showsBranches = false } }
            }
            SyncMenu(session: session, actions: model.actions)
        }
        .controlSize(.small).padding(.horizontal, 10).padding(.vertical, 5)
    }

    private func adjacent(_ step: Int, _ title: String, _ symbol: String) -> some View {
        let change = model.adjacentChange(step)
        return Button(title, systemImage: symbol) {
            if let current = model.adjacentChange(step) { model.show(current) }
        }
        .frame(width: 20).labelStyle(.iconOnly).buttonStyle(.borderless)
        .help(change.map { title + "，" + $0.path } ?? title).disabled(change == nil)
    }
}

/// 获取、拉取和推送，以及与上游的差距。
private struct SyncMenu: View {
    let session: ProjectSession
    let actions: GitActions

    var body: some View {
        let ref = session.snapshot.currentRef
        Menu {
            Button("获取") { actions.fetch() }.disabled(!session.isReady || session.snapshot.remotes.isEmpty)
            Button("拉取") { actions.pull() }.disabled(!session.canStartOperation || ref?.upstream == nil)
            Button("推送") { actions.push() }.disabled(!session.canStartOperation || session.snapshot.remotes.isEmpty || ref == nil)
        } label: {
            Text((["同步"] + counts(ref)).joined(separator: " ")).monospacedDigit()
        }
        .fixedSize().help(description(ref))
    }

    private func counts(_ ref: GitRef?) -> [String] {
        guard let ref, ref.upstream != nil, !ref.upstreamGone else { return [] }
        return [ref.ahead > 0 ? "↑\(ref.ahead)" : nil, ref.behind > 0 ? "↓\(ref.behind)" : nil].compactMap { $0 }
    }

    private func description(_ ref: GitRef?) -> String {
        guard let ref, let upstream = ref.upstream else { return "没有上游分支" }
        let name = upstream.replacing("refs/remotes/", with: "", maxReplacements: 1)
        return ref.upstreamGone ? "上游 \(name) 已删除" : "\(name)：领先 \(ref.ahead)，落后 \(ref.behind)"
    }
}
