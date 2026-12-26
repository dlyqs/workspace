import Foundation
import GitKit
import Observation
import WorkspaceCore

/// 只保存面板内的定位信息。文件相对于项目，Git 路径相对于工作树。
@MainActor @Observable
final class ReadingHistory {
    struct Revision: Equatable {
        let commit: String
        let parent: String?
    }
    enum Target: Equatable {
        case file(String)
        case change(GitFileChange.ID)
        case log(Revision, GitFileChange.ID?)

        var region: ProjectView {
            if case .file = self { return .files }
            return .git
        }
    }
    struct Entry: Equatable {
        var target: Target
        var line = 1
        var mode = MarkdownMode.reading
        var expanded = false
    }

    private(set) var back: [Entry] = []
    private(set) var forward: [Entry] = []
    // 滚动只改当前项，不需要每经过一行都更新按钮。
    @ObservationIgnored private(set) var current: Entry?
    var notice: String?
    @ObservationIgnored var task: Task<Void, Never>?

    func visit(_ entry: Entry) {
        task?.cancel()
        notice = nil
        guard current != entry else { return }
        if let current {
            // 选定提交后首次点选其中的文件，作为同一次查看。
            if case let .log(old, nil) = current.target, case let .log(new, _) = entry.target, old == new {
                self.current = entry
                forward.removeAll()
                return
            }
            back.append(current)
            if back.count >= 50 { back.removeFirst() }
        }
        current = entry
        forward.removeAll()
    }

    func update(_ entry: Entry) {
        if entry.target == current?.target { current = entry }
    }

    func next(forward: Bool) -> Entry? { forward ? self.forward.last : back.last }

    func advance(forward: Bool, valid: Bool) {
        let next = forward ? self.forward.popLast() : back.popLast()
        guard valid, let next, let current else { return }
        if forward { back.append(current) } else { self.forward.append(current) }
        self.current = next
    }
}

/// 差异的滚动位置与工作树源码行是两种坐标。
@MainActor @Observable
final class DiffPosition {
    private var request = FileViewerModel.Jump(line: 1)
    var prefersSplit = false
    private(set) var progress: String?

    func waitForDiff() async {
        progress = nil
        do {
            try await Task.sleep(for: .milliseconds(120))
            progress = "正在读取差异"
            try await Task.sleep(for: .milliseconds(880))
            progress = "正在等待 Git 返回并处理文件差异"
        } catch { return }
    }

    private(set) var columns: SplitDiff?
    @ObservationIgnored private weak var viewed: CodeContent?

    func prepareColumns(_ content: CodeContent) async {
        guard viewed === content, columns == nil, let lines = content.diff, let layout = content.layout else { return }
        let prepared = await Task.detached(priority: .userInitiated) { SplitDiff(lines: lines, layout: layout) }.value
        if !Task.isCancelled && viewed === content { columns = prepared }
    }
    private(set) var activeHunk = 0
    @ObservationIgnored private var hunks: [Int] = []

    func update(_ content: CodeContent, previous: CodeContent? = nil) {
        viewed = content
        columns = nil
        hunks = content.layout?.hunks ?? []
        // 同文件刷新时先寻找同一行内容。多个候选取靠近原位置的一处。
        if let previous, let old = previous.diff, let rows = content.diff, old.indices.contains(line - 1) {
            let anchor = old[line - 1]
            // 有界寻找，避免刷新时在主线程遍历十万行。
            if anchor.kind != .hunk {
                let range = rows.indices.clamped(to: max(0, line - 257)..<(line + 256))
                if let i = range.lazy.filter({ rows[$0].kind == anchor.kind && rows[$0].text == anchor.text })
                    .min(by: { abs($0 + 1 - line) < abs($1 + 1 - line) }) {
                    line = i + 1
                }
            }
        }
        line = min(line, max(content.lineCount, 1))
        request = .init(line: line)
        trackHunk()
        onScroll?()
    }

    private func trackHunk() {
        var low = 0, high = hunks.count
        while low < high {
            let mid = (low + high) / 2
            if hunks[mid] <= line { low = mid + 1 } else { high = mid }
        }
        let hunk = max(0, low - 1)
        if hunk != activeHunk { activeHunk = hunk }
    }

    func moveHunk(_ delta: Int) {
        let index = activeHunk + delta
        guard hunks.indices.contains(index) else { return }
        activeHunk = index
        line = hunks[index]
        request = .init(line: line, highlight: true)
        onScroll?()
    }

    // 同一请求在已挂载的视图中只执行一次，重新挂载时从最近滚动位置开始。
    var jump: FileViewerModel.Jump {
        var jump = request
        jump.line = line
        return jump
    }
    @ObservationIgnored private(set) var line = 1
    @ObservationIgnored var expanded = false
    @ObservationIgnored var onScroll: (() -> Void)?

    func reset(line: Int = 1, expanded: Bool = false) {
        self.line = line
        self.expanded = expanded
        progress = nil
        viewed = nil
        columns = nil
        hunks = []
        activeHunk = 0
        request = .init(line: line)
    }

    func scrolled(_ value: Double) {
        line = max(1, Int(value))
        trackHunk()
        onScroll?()
    }
}

extension ProjectWindowModel {
    public var canGoBack: Bool { (view == .git && reviewSource != nil) || canNavigate(forward: false) }
    public var canGoForward: Bool { canNavigate(forward: true) }
    public func goBack() {
        if view == .git && reviewSource != nil { reviewSource = nil; return }
        navigate(forward: false)
    }
    public func goForward() { navigate(forward: true) }

    private func canNavigate(forward: Bool) -> Bool {
        guard let entry = history.next(forward: forward) else { return false }
        return !isPinned || entry.target.region == view
    }

    func recordFile(_ viewer: FileViewerModel, visit: Bool) {
        guard let path = ProjectFiles.relative(viewer.path, in: session.path), viewer === self.viewer else { return }
        let entry = ReadingHistory.Entry(target: .file(path), line: viewer.currentLine, mode: viewer.mode)
        if visit { history.visit(entry) } else { history.update(entry) }
    }

    func recordChange(visit: Bool) {
        guard let change = changes.change else { return }
        let entry = ReadingHistory.Entry(target: .change(change.id), line: changes.position.line, expanded: changes.position.expanded)
        if visit { history.visit(entry) } else { history.update(entry) }
    }

    func recordLog(visit: Bool) {
        guard let commit = log.selection else { return }
        let revision = ReadingHistory.Revision(commit: commit, parent: log.parent)
        let entry = ReadingHistory.Entry(target: .log(revision, log.file?.id), line: log.position.line, expanded: log.position.expanded)
        if visit { history.visit(entry) } else { history.update(entry) }
    }

    private func navigate(forward: Bool) {
        guard canNavigate(forward: forward) else { return }
        cancelPreview()
        history.task?.cancel()
        history.notice = nil
        history.task = Task {
            while canNavigate(forward: forward), let entry = history.next(forward: forward) {
                let apply = await prepare(entry)
                guard !Task.isCancelled else { return }
                history.advance(forward: forward, valid: apply != nil)
                if let apply { apply(); return }
                history.notice = "已跳过移走、不可读或已失效的位置"
            }
        }
    }

    /// 先验证，再移动历史游标。回放不触发最近文件排序、提交勾选或 Git 操作。
    private func prepare(_ entry: ReadingHistory.Entry) async -> (() -> Void)? {
        switch entry.target {
        case let .file(path):
            let root = session.path
            let load = Task.detached(priority: .userInitiated) {
                try FileOpening.prepare(.init(path: path, line: nil), root: root)
            }
            guard let file = try? await load.value, file.isCurrent(in: root) else { return nil }
            return { self.restoreFile(file, entry: entry) }
        case let .change(id):
            guard let repository = session.repository, repository.isTrusted,
                  let status = try? await repository.status(), !Task.isCancelled,
                  session.repository?.worktree == repository.worktree,
                  let change = status.changes.first(where: { $0.id == id }) else { return nil }
            return {
                self.show(.changes)
                if !self.visibleChanges(in: change.area, status: status).contains(change) { self.changeFilter = "" }
                self.selectedChange = id
                self.changes.show(change, restoring: entry)
            }
        case let .log(revision, id):
            guard let repository = session.repository,
                  let details = try? await repository.details(revision.commit), !Task.isCancelled,
                  revision.parent.map(details.commit.parents.contains) ?? details.commit.parents.isEmpty,
                  let files = try? await repository.files(of: revision.commit, parent: revision.parent),
                  session.repository?.worktree == repository.worktree else { return nil }
            let file = files.first { $0.id == id }
            guard id == nil || file != nil else { return nil }
            return {
                self.log.restore(details, parent: revision.parent, files: files, file: file, entry: entry)
                self.show(.log)
            }
        }
    }
}

extension ProjectWindowModel {
    var fileChanges: [GitFileChange] {
        guard session.repository?.isTrusted == true, let file, let status = session.status else { return [] }
        return status.changes.filter { session.absolutePath($0.path) == file }
            .sorted { $0.area.rawValue < $1.area.rawValue }
    }

    func review(_ change: GitFileChange) {
        guard !isPinned else { history.notice = "请先取消固定，再查看 Git 变更"; return }
        guard let current = fileChanges.first(where: { $0.id == change.id }) else {
            history.notice = "变更已失效，请刷新后重试"
            return
        }
        if let viewer { recordFile(viewer, visit: true) }
        show(.changes)
        changeFilter = ""
        show(current)
    }

    func openExternally(_ path: String) {
        guard ProjectFiles.relative(path, in: session.path) != nil, ProjectFiles.identity(path) != nil else {
            history.notice = "请在访达中核对文件位置和权限后打开"
            return
        }
        host.openExternally(path)
    }

    /// 同时有两份差异时，索引行号不能直接用于工作树。
    func mapsToWorktree(_ change: GitFileChange) -> Bool {
        guard session.repository?.isTrusted == true, change.kind != .deleted, change.area != .conflicted else { return false }
        return change.area != .staged || session.status?.changes.contains { $0.path == change.path && $0.area != .staged } == false
    }

    func viewSource(_ change: GitFileChange, line: GitDiff.Line? = nil, historical: Bool = false, expected: ProjectFiles.Identity? = nil) {
        guard !isPinned else { history.notice = "请先取消固定，再查看文件"; return }
        guard let name = ProjectFiles.relative(session.absolutePath(change.path), in: session.path) else {
            history.notice = "文件不在当前项目内，请打开对应项目"
            return
        }
        if historical {
            guard log.file == change, section == .log else { return }
        } else {
            guard session.repository?.isTrusted == true, session.status?.changes.contains(change) == true else {
                history.notice = "变更已失效，请刷新后重试"
                return
            }
        }
        let root = session.path
        let target = !historical && mapsToWorktree(change) ? line : nil
        history.task?.cancel()
        history.task = Task {
            do {
                let file = try await Task.detached(priority: .userInitiated) {
                    let file = try FileOpening.prepare(.init(path: name, line: target?.new), root: root)
                    if let target, target.new != nil, case let .text(content, _) = file.state, !content.matches(target) {
                        throw FileOpening.Failure(note: "文件与差异已不同，请刷新后重试")
                    }
                    return file
                }.value
                guard !Task.isCancelled else { return }
                guard file.isCurrent(in: root), expected == nil || file.identity == expected, session.repository != nil,
                      historical ? log.file == change : session.status?.changes.contains(change) == true,
                      target?.new == nil || mapsToWorktree(change) else {
                    history.notice = "文件或变更已失效，请刷新后重试"
                    return
                }
                if historical { recordLog(visit: true) }
                else if changes.change == change { recordChange(visit: true) }
                showFile(file)
            } catch {
                if !Task.isCancelled { history.notice = error.localizedDescription }
            }
        }
    }
}
