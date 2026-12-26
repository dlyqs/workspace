import GitKit
import SwiftUI

/// 分支列表，以及切换、合并和同步。
public struct BranchMenu: View {
    @Bindable var model: ProjectWindowModel
    let dismiss: () -> Void
    private var session: ProjectSession { model.session }
    private var actions: GitActions { model.actions }

    public init(model: ProjectWindowModel, dismiss: @escaping () -> Void) {
        self.model = model
        self.dismiss = dismiss
    }

    public var body: some View {
        let filter = model.branchFilter.trimmingCharacters(in: .whitespaces)
        let local = refs(.local, filter), remote = refs(.remote, filter)
        VStack(alignment: .leading, spacing: 8) {
            Label(heading, systemImage: "arrow.triangle.branch").fontWeight(.medium)
                .lineLimit(2).truncationMode(.middle).help(heading)
            Text(GitText.syncStatus(session)).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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
        let branch = GitText.branch(session.snapshot)
        guard let upstream = session.snapshot.currentRef?.upstream else { return "\(branch) · 未设置上游" }
        return "\(branch) → \(GitText.upstreamName(upstream))"
    }

    private func refs(_ kind: GitRef.Kind, _ filter: String) -> [GitRef] {
        session.snapshot.refs(kind).filter { filter.isEmpty || $0.shortName.localizedCaseInsensitiveContains(filter) }
    }

    private func run(_ action: () -> Void) {
        dismiss()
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

    let available: CGSize

    public init(prompt: OperationPrompt, available: CGSize = CGSize(width: 900, height: 580), dismiss: @escaping () -> Void) {
        self.prompt = prompt
        self.available = available
        self.dismiss = dismiss
    }

    public var body: some View {
        if let review = prompt.review {
            CommitReviewView(review: review, prompt: prompt, dismiss: dismiss)
                .frame(width: min(900, max(340, available.width)), height: min(580, max(400, available.height)))
        } else {
            standard
        }
    }

    private var standard: some View {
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
        .padding(20).frame(width: min(440, max(340, available.width)))
    }
}
