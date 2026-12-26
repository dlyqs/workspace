import Foundation
import GitKit
import Observation

/// 提交面板的勾选与消息。
@MainActor @Observable
public final class CommitModel {
    var message = "" {
        didSet { if message != oldValue { revision &+= 1 } }
    }
    private(set) var revision = 0
    private(set) var selection: Set<GitFileChange.ID> = [] {
        didSet { if selection != oldValue { revision &+= 1 } }
    }
    private(set) var partiallyStaged: Set<String> = []
    @ObservationIgnored private var known: Set<GitFileChange.ID> = []

    /// 已暂存的内容默认勾选，其他内容由用户选择。已有的选择保持不变。
    func reconcile(_ status: GitStatus) {
        let current = Set(status.changes.map(\.id))
        partiallyStaged = status.partiallyStaged
        selection.formIntersection(current)
        selection.formUnion(current.subtracting(known).filter { $0.area == .staged })
        known = current
        // 部分暂存的文件选中工作树内容时，必然包含已暂存部分。
        for id in selection where id.area == .unstaged && partiallyStaged.contains(id.path) {
            selection.insert(.init(area: .staged, path: id.path))
        }
    }

    func set(_ change: GitFileChange, selected: Bool) {
        let id = change.id, isPartial = partiallyStaged.contains(change.path)
        if selected {
            selection.insert(id)
            if isPartial, change.area == .unstaged { selection.insert(.init(area: .staged, path: change.path)) }
        } else {
            selection.remove(id)
            if isPartial, change.area == .staged { selection.remove(.init(area: .unstaged, path: change.path)) }
        }
    }

    func selected(in status: GitStatus) -> [GitFileChange] { status.changes.filter { selection.contains($0.id) } }

    var combinedPaths: [String] {
        partiallyStaged.filter { selection.contains(.init(area: .unstaged, path: $0)) }.sorted()
    }

    /// 仅提交已暂存部分的文件，需要明确告知用户。
    var partialPaths: [String] {
        partiallyStaged.filter { selection.contains(.init(area: .staged, path: $0)) && !selection.contains(.init(area: .unstaged, path: $0)) }.sorted()
    }
}
