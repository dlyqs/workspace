import Foundation
import GitKit

/// 不可变版本在 Git 区域临时阅读，不会把对象编号写入文件历史或最近打开。
struct ReviewSource {
    let path: String
    let version: String
    let content: CodeContent
    let jump: FileViewerModel.Jump
}

extension ProjectWindowModel {
    /// 上下文行可由任一列打开。行号栏已将未选一侧置空，正文菜单默认新侧。
    func openReviewLine(_ line: GitDiff.Line, in change: GitFileChange, content: CodeContent, historical: Bool) {
        guard let repository = session.repository, let layout = content.layout,
              let number = line.new ?? line.old, number > 0,
              section == (historical ? .log : .changes),
              historical ? log.file == change && log.diff.content === content
                         : changes.change == change && changes.state.content === content else { return }
        let old = line.new == nil
        let path = old ? change.originalPath ?? change.path : change.path
        let version: String
        if historical {
            guard let id = old ? log.parent : log.selection else { return }
            version = String(id.prefix(8))
        } else {
            guard repository.isTrusted, session.status?.changes.contains(change) == true else {
                history.notice = "变更已失效，请刷新后重试"
                return
            }
            if !old && (change.area == .unstaged || change.area == .untracked) {
                guard let identity = changes.fileIdentity, ProjectFiles.identity(session.absolutePath(path)) == identity else {
                    history.notice = "工作区文件已变化或路径不可读，请重新读取差异"
                    return
                }
                viewSource(change, line: line, expected: identity)
                return
            }
            version = change.area == .staged && old ? "HEAD" : "暂存区"
        }
        guard let object = old ? layout.oldBlob : layout.newBlob, ProjectFiles.valid(path) else {
            history.notice = "无法确定此行的源版本，请重新读取差异"
            return
        }
        history.task?.cancel()
        history.notice = nil
        history.task = Task {
            do {
                guard let data = try await repository.reviewBlob(object) else {
                    throw FileOpening.Failure(note: "该版本超过 10 MiB，无法定位源码")
                }
                let source = try await Task.detached(priority: .userInitiated) {
                    guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
                        throw FileOpening.Failure(note: "该版本不是可定位的 UTF-8 文本")
                    }
                    let code = CodeContent(file: text)
                    var target = line
                    target.new = number
                    guard code.matches(target) else { throw FileOpening.Failure(note: "源码与差异不符，请重新读取") }
                    return code
                }.value
                guard !Task.isCancelled, session.repository?.gitDirectory == repository.gitDirectory,
                      historical ? log.diff.content === content : changes.state.content === content else { return }
                reviewSource = ReviewSource(path: path, version: "\(version) · \(object.prefix(8))", content: source,
                                            jump: .init(line: number, highlight: true))
            } catch {
                guard !Task.isCancelled else { return }
                history.notice = (error as? FileOpening.Failure)?.note ?? "此版本已不可读，请刷新后重试"
            }
        }
    }
}
