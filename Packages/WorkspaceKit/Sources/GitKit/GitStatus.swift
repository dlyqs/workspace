import Foundation

public struct GitFileChange: Identifiable, Hashable, Sendable {
    public enum Area: Int, Sendable, CaseIterable { case conflicted, staged, unstaged, untracked }
    public enum Kind: Sendable, Hashable { case added, modified, deleted, renamed, copied, typeChanged, conflicted }

    public struct ID: Hashable, Sendable {
        public var area: Area
        public var path: String
        public init(area: Area, path: String) { self.area = area; self.path = path }
    }

    public var area: Area
    public var kind: Kind
    public var path: String
    public var originalPath: String?
    /// 冲突代码，例如 `UU` 或 `DU`。
    public var conflictCode: String?
    /// 索引与 HEAD 中的内容标识，用于在写入前判断用户看到的内容是否仍然有效。
    public var signature: String

    public init(area: Area, kind: Kind, path: String, originalPath: String? = nil, conflictCode: String? = nil, signature: String = "") {
        self.area = area
        self.kind = kind
        self.path = path
        self.originalPath = originalPath
        self.conflictCode = conflictCode
        self.signature = signature
    }

    public var id: ID { ID(area: area, path: path) }
    /// 检查状态扫描和差异读取之间索引是否变化。纯改名或权限变化没有 index 行。
    public func matchesIndex(in diff: GitDiff) -> Bool {
        let ids = signature.split(separator: " ")
        switch area {
        case .staged where ids.count == 4:
            return diff.oldBlob.map { $0 == ids[2] } != false && diff.newBlob.map { $0 == ids[3] } != false
        case .unstaged where ids.count == 2:
            return diff.oldBlob.map { $0 == ids[1] } != false
        default: return true
        }
    }

    /// 重命名同时涉及新旧两个路径，提交和暂存时必须一起处理。
    public var paths: [String] { [path] + (kind == .renamed ? [originalPath].compactMap { $0 } : []) }
}

public struct GitStatus: Equatable, Sendable {
    public var head: String?
    public var branch: String?
    public var upstream: String?
    public var ahead = 0
    public var behind = 0
    public var changes: [GitFileChange] = []
    public var isTruncated = false

    public init() {}

    public func changes(in area: GitFileChange.Area) -> [GitFileChange] { changes.filter { $0.area == area } }
    /// 同时有已暂存和未暂存内容的文件。
    public var partiallyStaged: Set<String> {
        Set(changes(in: .staged).map(\.path)).intersection(changes(in: .unstaged).map(\.path))
    }

    /// 解析 `git status --porcelain=v2 --branch -z`。
    static func parse(_ data: Data) -> GitStatus {
        var status = GitStatus()
        var records = GitOutput.split(data).makeIterator()
        while let record = records.next() {
            switch record.first {
            case "#":
                let parts = record.split(separator: " ", maxSplits: 2).map(String.init)
                guard parts.count == 3 else { continue }
                switch parts[1] {
                case "branch.oid": status.head = parts[2] == "(initial)" ? nil : parts[2]
                case "branch.head": status.branch = parts[2] == "(detached)" ? nil : parts[2]
                case "branch.upstream": status.upstream = parts[2]
                case "branch.ab":
                    let counts = parts[2].split(separator: " ").compactMap { Int($0) }
                    if counts.count == 2 { status.ahead = counts[0]; status.behind = -counts[1] }
                default: break
                }
            case "1", "2":
                let isRename = record.first == "2"
                let parts = record.split(separator: " ", maxSplits: isRename ? 9 : 8, omittingEmptySubsequences: false).map(String.init)
                guard parts.count == (isRename ? 10 : 9), parts[1].count == 2 else { continue }
                let original = isRename ? records.next() : nil
                let path = parts.last!
                let (x, y) = (parts[1].first!, parts[1].last!)
                if let kind = kind(x) {
                    status.changes.append(GitFileChange(area: .staged, kind: kind, path: path,
                        originalPath: x == "R" || x == "C" ? original : nil, signature: "\(x) \(parts[4]) \(parts[6]) \(parts[7])"))
                }
                if let kind = kind(y) {
                    status.changes.append(GitFileChange(area: .unstaged, kind: kind, path: path,
                        originalPath: y == "R" || y == "C" ? original : nil, signature: "\(y) \(parts[7])"))
                }
            case "u":
                let parts = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 11 else { continue }
                status.changes.append(GitFileChange(area: .conflicted, kind: .conflicted, path: parts[10],
                                                    conflictCode: parts[1], signature: parts[7...9].joined(separator: " ")))
            case "?":
                status.changes.append(GitFileChange(area: .untracked, kind: .added, path: String(record.dropFirst(2))))
            default: break
            }
        }
        return status
    }

    private static func kind(_ code: Character) -> GitFileChange.Kind? {
        switch code {
        case "A": .added
        case "M": .modified
        case "D": .deleted
        case "R": .renamed
        case "C": .copied
        case "T": .typeChanged
        default: nil
        }
    }
}

/// 尚未结束的合并或变基。只依据仓库中的实际文件判断，重启后同样有效。
public struct GitOperation: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case merge, rebase, cherryPick, revert, applyPatches

        public var command: String {
            switch self {
            case .merge: "merge"
            case .rebase: "rebase"
            case .cherryPick: "cherry-pick"
            case .revert: "revert"
            case .applyPatches: "am"
            }
        }
    }

    public var kind: Kind
    /// 变基开始时所在的分支。
    public var branch: String?
    /// 被合并的提交，或变基的目标提交。
    public var target: String?
    public var step: Int?
    public var total: Int?

    static func read(_ directory: URL) -> GitOperation? {
        func text(_ name: String) -> String? {
            (try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) }
        func number(_ name: String) -> Int? { text(name).flatMap { Int($0) } }
        func branch(_ name: String) -> String? {
            text(name).flatMap { $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : nil }
        }
        // 变基过程中也会短暂出现 CHERRY_PICK_HEAD，因此先判断变基。
        if exists("rebase-merge") {
            return GitOperation(kind: .rebase, branch: branch("rebase-merge/head-name"), target: text("rebase-merge/onto"),
                                step: number("rebase-merge/msgnum"), total: number("rebase-merge/end"))
        }
        if exists("rebase-apply") {
            return GitOperation(kind: exists("rebase-apply/applying") ? .applyPatches : .rebase, branch: branch("rebase-apply/head-name"),
                                target: text("rebase-apply/onto"), step: number("rebase-apply/next"), total: number("rebase-apply/last"))
        }
        if exists("MERGE_HEAD") {
            return GitOperation(kind: .merge, target: text("MERGE_HEAD")?.split(separator: "\n").first.map(String.init))
        }
        if exists("CHERRY_PICK_HEAD") { return GitOperation(kind: .cherryPick, target: text("CHERRY_PICK_HEAD")) }
        if exists("REVERT_HEAD") { return GitOperation(kind: .revert, target: text("REVERT_HEAD")) }
        return nil
    }
}
