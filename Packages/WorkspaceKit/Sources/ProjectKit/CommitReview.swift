import Foundation
import GitKit
import Observation

/// 确认页独立于主面板的阅读位置。其他窗口仍能改选或写草稿，旧确认立即失效。
@MainActor @Observable
final class CommitReview {
    let session: ProjectSession
    let preview: GitCommitPreview
    let revision: Int
    let message: String
    let selection: [GitFileChange]
    let head: String?
    let branch: String
    let push: GitPushPlan?
    let combined: Set<String>
    let position = DiffPosition()
    private(set) var current: GitFileChange
    private(set) var state = DiffState.loading
    private(set) var failure: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(session: ProjectSession, preview: GitCommitPreview, status: GitStatus, selection: [GitFileChange], push: GitPushPlan?) {
        self.session = session
        self.preview = preview
        self.selection = selection
        self.push = push
        message = session.commit.message
        revision = session.commit.revision
        combined = Set(session.commit.combinedPaths)
        head = status.head
        branch = GitText.branch(session.snapshot)
        current = preview.included[0]
        show(current)
    }

    var isLoading: Bool {
        if case .loading = state { return true }
        return false
    }

    var changed: Bool { session.commit.revision != revision || session.snapshot.head != head || GitText.branch(session.snapshot) != branch }

    func versions(_ item: GitFileChange) -> String {
        let start = head == nil ? "空树" : "HEAD"
        switch item.area {
        case .staged: return "\(start) → 暂存区"
        case .untracked: return "新增 → 工作区"
        default:
            guard preview.included.contains(item) else { return "暂存区 → 工作区" }
            return "\(start) → 工作区" + (combined.contains(item.path) ? "（含暂存）" : "")
        }
    }

    func show(_ item: GitFileChange, expand: Bool = false) {
        task?.cancel()
        current = item
        position.reset(line: 1, expanded: expand)
        state = .loading
        task = Task { [weak self, preview] in
            do {
                let diff = try await preview.diff(item, limit: expand ? 64 << 20 : GitRepository.previewLimit)
                let state = await DiffState.make(diff)
                guard let self, !Task.isCancelled, current == item else { return }
                if let content = state.content { position.update(content) }
                self.state = state
            } catch {
                guard let self, !Task.isCancelled else { return }
                let reason = GitText.describe(error).title
                failure = reason
                state = .message(reason)
            }
        }
    }

    func stop() { task?.cancel() }
    func finishLoading() async { await task?.value }
}
