import GitKit
import SwiftUI

struct CommitReviewView: View {
    let review: CommitReview
    let prompt: OperationPrompt
    let dismiss: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let narrow = proxy.size.width < 680
            VStack(spacing: 0) {
                header
                Divider()
                if narrow {
                    compactPaths.frame(height: min(168, proxy.size.height * 0.30))
                    Divider()
                    difference
                } else {
                    HStack(spacing: 0) {
                        paths.frame(width: min(320, proxy.size.width * 0.34))
                        Divider()
                        difference
                    }
                }
                Divider()
                footer
            }
        }
        .onDisappear { review.stop() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(prompt.title).font(.title3.weight(.semibold))
                Spacer()
                Label(review.branch, systemImage: "arrow.triangle.branch")
                    .lineLimit(1).truncationMode(.middle).help(review.branch)
            }
            Text(review.message).lineLimit(2).help(review.message).textSelection(.enabled)
            if let push = review.push {
                let extra = push.setsUpstream ? "，并设置上游" : ""
                Label("\(push.branch) → \(push.destination)\(push.createsRemoteBranch ? "（新建）" : "")\(extra)",
                      systemImage: "arrow.up.circle").fontWeight(.medium).foregroundStyle(.primary)
                    .lineLimit(2).truncationMode(.middle).help("\(push.branch) → \(push.destination)")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var selected: Binding<GitFileChange.ID?> {
        Binding(get: { review.current.id }, set: { id in
            if let item = review.preview.included.first(where: { $0.id == id }) ?? review.preview.remaining.first(where: { $0.id == id }) {
                review.show(item)
            }
        })
    }

    private var compactPaths: some View {
        let included = review.preview.included, remaining = review.preview.remaining
        let showsIncluded = included.contains(review.current)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("核对版本", selection: Binding(get: { showsIncluded }, set: { show in
                    if let item = (show ? included : remaining).first { review.show(item) }
                })) {
                    Text("本次提交 \(included.count)").tag(true)
                    Text("留在工作区 \(Set(remaining.map(\.path)).count)").tag(false).disabled(remaining.isEmpty)
                }.labelsHidden().pickerStyle(.segmented)
                if let push = review.push, push.count > 0 {
                    Menu("另推 \(push.count) 项") {
                        ForEach(push.commits) { commit in Text("\(commit.id.prefix(8))  \(commit.subject)") }
                        if push.count > push.commits.count { Text("另有 \(push.count - push.commits.count) 个提交") }
                    }.fixedSize()
                }
            }.padding(.horizontal, 12).padding(.vertical, 6)
            ScrollViewReader { proxy in
                List(selection: selected) {
                    ForEach(showsIncluded ? included : remaining) { item in row(item) }
                }
                .listStyle(.inset).scrollContentBackground(.hidden)
                .onChange(of: review.current.id, initial: true) { _, id in proxy.scrollTo(id) }
            }
        }
    }

    private var paths: some View {
        List(selection: selected) {
            Section("本次提交 · \(review.preview.included.count) 个文件") {
                ForEach(review.preview.included) { item in row(item) }
            }
            if !review.preview.remaining.isEmpty {
                Section("留在工作区 · \(Set(review.preview.remaining.map(\.path)).count) 个文件") {
                    ForEach(review.preview.remaining) { item in row(item) }
                }
            }
            if let push = review.push, push.count > 0 {
                Section("同时推送 · \(push.count) 个已有提交") {
                    ForEach(push.commits) { commit in
                        Text("\(commit.id.prefix(8))  \(commit.subject)").lineLimit(2).help(commit.subject)
                    }
                    if push.count > push.commits.count { Text("另有 \(push.count - push.commits.count) 个提交") }
                }
            }
        }
        .listStyle(.inset).scrollContentBackground(.hidden)
    }

    private func row(_ item: GitFileChange) -> some View {
        let path = item.originalPath.map { "\($0) → \(item.path)" } ?? item.path
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            ChangeLetter(change: item)
            VStack(alignment: .leading, spacing: 2) {
                Text(path).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(review.versions(item)).font(.callout).foregroundStyle(Color.primary.opacity(0.82))
            }
        }
        .padding(.vertical, 4).help(path).tag(item.id)
    }

    private var difference: some View {
        let item = review.current
        let included = review.preview.included.contains(item)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.path).lineLimit(1).truncationMode(.middle).help(item.path).textSelection(.enabled)
                    Text("\(included ? "本次提交" : "保留") · \(review.versions(item))")
                        .font(.callout).foregroundStyle(Color.primary.opacity(0.82))
                }
                Spacer(minLength: 4)
                if case let .text(_, summary, _) = review.state {
                    Text(summary).font(.callout.monospacedDigit()).foregroundStyle(Color.primary.opacity(0.82))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            DiffStateView(state: review.state, identity: "\(item.area)\(item.path)", emptyText: "没有内容",
                          position: review.position, retry: { review.show(item) }) { review.show(item, expand: true) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if review.changed || review.failure != nil {
                Label(review.failure ?? "草稿、勾选或分支已变化，请取消后重新核对", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.primary)
            }
            HStack {
                let count = review.preview.included.count
                Text(review.push.map { "本次 \(count) 个文件 · 共推送 \($0.count + 1) 个提交" } ?? "\(count) 个文件 · 仅提交到本地")
                    .font(.callout).foregroundStyle(Color.primary.opacity(0.82))
                Spacer(minLength: 4)
                Button("取消", role: .cancel, action: dismiss).keyboardShortcut(.cancelAction)
                Button(prompt.confirm) {
                    dismiss()
                    prompt.perform(prompt)
                }
                .buttonStyle(.borderedProminent)
                .disabled(review.changed || review.failure != nil || review.isLoading || !review.session.canStartOperation)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}
