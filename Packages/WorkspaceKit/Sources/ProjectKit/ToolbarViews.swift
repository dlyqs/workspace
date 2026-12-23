import GitKit
import SwiftUI

/// 工具栏左侧的项目、分支与同步状态。没有项目时不显示 Git 控件。
public struct ProjectToolbar: View {
    @Bindable var model: ProjectWindowModel

    public init(model: ProjectWindowModel) { self.model = model }

    public var body: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(model.library.records.prefix(10)) { record in Button(record.name) { model.open(record.path) }.help(record.path) }
                Divider()
                Button("打开文件夹") { model.host.chooseFolder() }
                if model.session != nil { Button("关闭项目") { model.closeProject() } }
            } label: {
                Label(model.session?.name ?? "打开项目", systemImage: "folder").labelStyle(.titleAndIcon).lineLimit(1)
            }
            .frame(maxWidth: 180).fixedSize()
            if let session = model.session, let actions = model.actions, session.repository != nil {
                Button { model.showsBranches.toggle() } label: {
                    Label(branch(session.snapshot), systemImage: "arrow.triangle.branch").labelStyle(.titleAndIcon).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: 200).fixedSize().help("分支")
                .popover(isPresented: $model.showsBranches, arrowEdge: .bottom) { BranchMenu(model: model, session: session, actions: actions) }
                sync(session)
                activity(session)
            }
        }
    }

    private func branch(_ snapshot: GitSnapshot) -> String {
        if let name = snapshot.operation?.branch ?? snapshot.branch { return name }
        return snapshot.head.map { "游离 \($0.prefix(8))" } ?? "尚无提交"
    }

    @ViewBuilder private func sync(_ session: ProjectSession) -> some View {
        if let ref = session.snapshot.currentRef, let upstream = ref.upstream {
            let name = upstream.replacing("refs/remotes/", with: "", maxReplacements: 1)
            Group {
                if ref.upstreamGone { Text("上游已删除") }
                else if ref.ahead == 0, ref.behind == 0 { Image(systemName: "checkmark").accessibilityLabel("与上游一致") }
                else { Text([ref.ahead > 0 ? "↑\(ref.ahead)" : nil, ref.behind > 0 ? "↓\(ref.behind)" : nil].compactMap { $0 }.joined(separator: " ")).monospacedDigit() }
            }
            .font(.callout).foregroundStyle(.secondary)
            .help("\(name)：领先 \(ref.ahead)，落后 \(ref.behind)")
        }
    }

    @ViewBuilder private func activity(_ session: ProjectSession) -> some View {
        if let title = session.activity {
            ProgressView().controlSize(.small)
            Text(title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Button("取消", systemImage: "xmark.circle") { session.cancelOperation() }.labelStyle(.iconOnly).buttonStyle(.borderless).help("取消")
        } else if let notice = session.notice, notice.level != .success {
            Button { model.showsNotice.toggle() } label: {
                Label(notice.title, systemImage: "exclamationmark.triangle.fill").labelStyle(.titleAndIcon).lineLimit(1).foregroundStyle(.orange)
            }
            .buttonStyle(.borderless).frame(maxWidth: 220)
            .popover(isPresented: $model.showsNotice, arrowEdge: .bottom) {
                NoticeView(notice: notice) { model.showsNotice = false; session.notice = nil }.padding(12).frame(width: 340)
            }
        } else if session.snapshot.operation != nil {
            Button("需要处理") { model.mode = .commit }.help(GitText.operation(session.snapshot) ?? "")
        }
    }
}

struct BranchMenu: View {
    @Bindable var model: ProjectWindowModel
    let session: ProjectSession
    let actions: GitActions

    var body: some View {
        let filter = model.branchFilter.trimmingCharacters(in: .whitespaces)
        let local = refs(.local, filter), remote = refs(.remote, filter)
        VStack(alignment: .leading, spacing: 8) {
            Text(heading).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if session.isTrusted {
                HStack {
                    Button("获取") { run(actions.fetch) }.disabled(!session.isReady || session.snapshot.remotes.isEmpty)
                    Button("拉取") { run(actions.pull) }.disabled(!session.canStartOperation || session.snapshot.currentRef?.upstream == nil)
                    Button("推送") { run(actions.push) }.disabled(!session.canStartOperation || session.snapshot.remotes.isEmpty || session.snapshot.currentRef == nil)
                    Spacer(minLength: 0)
                    Button("新建分支") { run { actions.createBranch(from: nil) } }.disabled(!session.canStartOperation)
                }
            } else {
                HStack {
                    Text("信任此项目后可切换和同步").foregroundStyle(.secondary)
                    Spacer()
                    Button("信任此项目") { run(actions.requestTrust) }
                }
            }
            TextField("搜索分支", text: $model.branchFilter, prompt: Text("搜索分支")).textFieldStyle(.roundedBorder).labelsHidden()
            List {
                if !local.isEmpty { Section("本地") { ForEach(local) { row($0) } } }
                if !remote.isEmpty { Section("远程") { ForEach(remote) { row($0) } } }
                if local.isEmpty, remote.isEmpty { Text(filter.isEmpty ? "还没有分支" : "没有匹配的分支").foregroundStyle(.secondary) }
            }
            .listStyle(.plain).frame(height: 300)
        }
        .padding(12).frame(width: 380)
    }

    private var heading: String {
        guard let ref = session.snapshot.currentRef else { return session.name }
        let upstream = ref.upstream.map { " → \($0.replacing("refs/remotes/", with: "", maxReplacements: 1))，领先 \(ref.ahead)，落后 \(ref.behind)" } ?? "，没有上游"
        return "\(session.name)：\(ref.shortName)\(upstream)"
    }

    private func refs(_ kind: GitRef.Kind, _ filter: String) -> [GitRef] {
        session.snapshot.refs(kind).filter { filter.isEmpty || $0.shortName.localizedCaseInsensitiveContains(filter) }
    }

    private func run(_ action: () -> Void) {
        model.showsBranches = false
        action()
    }

    private func row(_ ref: GitRef) -> some View {
        let isCurrent = ref.kind == .local && ref.shortName == session.snapshot.branch
        let current = session.snapshot.branch ?? "当前提交"
        return Menu {
            if !isCurrent { Button("切换到 \(ref.shortName)") { run { actions.switchTo(ref) } } }
            Button("从 \(ref.shortName) 新建分支") { run { actions.createBranch(from: ref) } }
            if !isCurrent {
                Divider()
                Button("将 \(ref.shortName) 合并到当前分支 \(current)") { run { actions.integrate(.merge, ref) } }
                Button("将当前分支 \(current) 变基到 \(ref.shortName)") { run { actions.integrate(.rebase, ref) } }
            }
        } label: {
            HStack {
                Image(systemName: isCurrent ? "checkmark" : "arrow.triangle.branch").frame(width: 16)
                Text(ref.shortName).fontWeight(isCurrent ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if ref.ahead > 0 { Text("↑\(ref.ahead)") }
                if ref.behind > 0 { Text("↓\(ref.behind)") }
            }
            .contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).listRowSeparator(.hidden)
        .disabled(!session.canStartOperation)
        .help(ref.name)
    }
}

/// Git 操作的统一确认框。
public struct OperationPromptView: View {
    @Bindable var prompt: OperationPrompt
    let dismiss: () -> Void

    public init(prompt: OperationPrompt, dismiss: @escaping () -> Void) {
        self.prompt = prompt
        self.dismiss = dismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(prompt.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(prompt.facts.indices, id: \.self) { index in
                    GridRow {
                        Text(prompt.facts[index].label).foregroundStyle(.secondary)
                        Text(prompt.facts[index].value).textSelection(.enabled).lineLimit(3).truncationMode(.middle)
                    }
                }
            }
            if let label = prompt.fieldLabel {
                TextField(label, text: $prompt.text, prompt: Text(label)).textFieldStyle(.roundedBorder).labelsHidden()
            }
            if let option = prompt.option { Toggle(option, isOn: $prompt.isOptionOn) }
            if !prompt.commits.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(prompt.commits) { commit in
                            HStack(alignment: .firstTextBaseline) {
                                Text(commit.id.prefix(8)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                                Text(commit.subject).lineLimit(1)
                            }
                        }
                        if prompt.total > prompt.commits.count { Text("另有 \(prompt.total - prompt.commits.count) 个提交").foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(height: min(CGFloat(prompt.commits.count + 1) * 20 + 8, 150))
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
            }
            ForEach(prompt.warnings, id: \.self) { warning in
                Label(warning, systemImage: "info.circle").foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel, action: dismiss).keyboardShortcut(.cancelAction)
                if let alternative = prompt.alternative {
                    Button(alternative.title) { dismiss(); alternative.perform() }
                }
                // 会丢弃内容的操作不设默认键，避免误按回车。
                if prompt.isDestructive {
                    Button(prompt.confirm, role: .destructive) { dismiss(); prompt.perform(prompt) }
                } else {
                    Button(prompt.confirm) { dismiss(); prompt.perform(prompt) }.keyboardShortcut(.defaultAction)
                        .disabled(prompt.fieldLabel != nil && prompt.text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .padding(20).frame(width: 440)
    }
}
