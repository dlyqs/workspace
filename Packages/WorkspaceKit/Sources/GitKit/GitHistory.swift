import Foundation

public struct GitRef: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable { case local, remote, tag }

    public var name: String
    public var kind: Kind
    /// 指向的提交。附注标签已解析到提交。
    public var commit: String
    public var upstream: String?
    public var ahead = 0
    public var behind = 0
    public var upstreamGone = false

    public var id: String { name }
    public var shortName: String { Self.short(name) }

    static func short(_ name: String) -> String {
        for prefix in ["refs/heads/", "refs/remotes/", "refs/tags/"] where name.hasPrefix(prefix) { return String(name.dropFirst(prefix.count)) }
        return name
    }

    static let format = ["refname", "symref", "objecttype", "objectname", "*objecttype", "*objectname", "upstream", "upstream:track,nobracket"]
        .map { "%(\($0))" }.joined(separator: "%00")

    static func parse(_ data: Data) -> [GitRef] {
        data.split(separator: 0x0A).compactMap { line in
            let fields = GitOutput.split(Data(line) + [0])
            // 跳过 origin/HEAD 等符号引用，以及指向非提交对象的标签。
            guard fields.count == 8, fields[1].isEmpty else { return nil }
            let kind: Kind
            if fields[0].hasPrefix("refs/heads/") { kind = .local }
            else if fields[0].hasPrefix("refs/remotes/") { kind = .remote }
            else { kind = .tag }
            guard let commit = fields[2] == "commit" ? fields[3] : fields[4] == "commit" ? fields[5] : nil else { return nil }
            var ref = GitRef(name: fields[0], kind: kind, commit: commit, upstream: fields[6].isEmpty ? nil : fields[6])
            ref.upstreamGone = fields[7] == "gone"
            for part in fields[7].components(separatedBy: ", ") {
                let words = part.split(separator: " ")
                guard words.count == 2, let count = Int(words[1]) else { continue }
                if words[0] == "ahead" { ref.ahead = count } else if words[0] == "behind" { ref.behind = count }
            }
            return ref
        }
    }
}

public struct GitCommit: Identifiable, Hashable, Sendable {
    public var id: String
    public var parents: [String]
    public var author: String
    public var email: String
    public var date: Date
    public var subject: String

    static let format = "%H%x00%P%x00%an%x00%ae%x00%at%x00%s"

    static func parse(_ fields: [String]) -> [GitCommit] {
        stride(from: 0, to: fields.count - fields.count % 6, by: 6).map { index in
            GitCommit(id: fields[index], parents: fields[index + 1].split(separator: " ").map(String.init),
                      author: fields[index + 2], email: fields[index + 3],
                      date: Date(timeIntervalSince1970: Double(fields[index + 4]) ?? 0), subject: fields[index + 5])
        }
    }
}

extension [GitCommit] {
    /// 同一秒内的提交可能父先于子。只在页内调整，其余保持 Git 给出的顺序。
    func childrenFirst() -> [GitCommit] {
        var children: [String: Int] = [:]
        for parent in flatMap(\.parents) { children[parent, default: 0] += 1 }
        var waiting: [String: GitCommit] = [:], result: [GitCommit] = []
        result.reserveCapacity(count)
        for commit in self {
            guard children[commit.id, default: 0] == 0 else { waiting[commit.id] = commit; continue }
            var ready = [commit]
            while let next = ready.popLast() {
                result.append(next)
                for parent in next.parents.reversed() {
                    children[parent]! -= 1
                    if children[parent] == 0, let released = waiting.removeValue(forKey: parent) { ready.append(released) }
                }
            }
        }
        return result
    }
}

public struct GitCommitDetails: Equatable, Sendable {
    public var commit: GitCommit
    public var committer: String
    public var committerEmail: String
    public var commitDate: Date
    public var message: String
}

public struct GitLogQuery: Equatable, Sendable {
    public enum Scope: Hashable, Sendable { case all, head, ref(String) }

    public var scope = Scope.all
    public var author = ""
    public var text = ""

    public init() {}

    /// 过滤后的提交不再相邻，无法画出正确的分支线。
    public var isFiltered: Bool { !author.isEmpty || !text.isEmpty }
}

/// 逐行计算分支线。列位置固定，翻页时保留状态即可继续。
public struct GitGraph: Sendable {
    public struct Line: Equatable, Sendable {
        public enum Half: Sendable { case top, bottom, full }
        /// 上端或圆点所在列，到下端或圆点所在列。
        public var from: Int
        public var to: Int
        public var half: Half
        public var color: Int
    }

    public struct Row: Equatable, Sendable {
        public var column: Int
        public var color: Int
        public var lines: [Line]
        public var width: Int
    }

    private struct Lane { var next: String; var color: Int }
    private var lanes: [Lane?] = []
    private var seen = Set<String>()
    private var nextColor = 0

    public init() {}

    public mutating func append(_ commit: GitCommit) -> Row {
        var lines: [Line] = []
        let incoming = lanes.indices.filter { lanes[$0]?.next == commit.id }
        let column = incoming.first ?? freeLane()
        let color: Int
        if let first = incoming.first { color = lanes[first]!.color } else { color = takeColor() }
        for index in lanes.indices {
            guard let lane = lanes[index] else { continue }
            if lane.next == commit.id {
                lines.append(Line(from: index, to: column, half: .top, color: lane.color))
                lanes[index] = nil
            } else {
                lines.append(Line(from: index, to: index, half: .full, color: lane.color))
            }
        }
        let widthBefore = max(lanes.count, column + 1)
        seen.insert(commit.id)
        var usesOwnColumn = false
        for (index, parent) in commit.parents.enumerated() {
            // 第一父提交沿用本列，使主线保持笔直，到达该提交时各列再汇合。
            if index > 0, let existing = lanes.firstIndex(where: { $0?.next == parent }) {
                lines.append(Line(from: column, to: existing, half: .bottom, color: lanes[existing]!.color))
                continue
            }
            // 提交时间错乱时父提交可能已经列出，此时不再延伸，否则会留下没有终点的线。
            guard !seen.contains(parent) else { continue }
            let target = usesOwnColumn ? freeLane() : column
            let laneColor = usesOwnColumn ? takeColor() : color
            usesOwnColumn = true
            lanes[target] = Lane(next: parent, color: laneColor)
            lines.append(Line(from: column, to: target, half: .bottom, color: laneColor))
        }
        while let last = lanes.last, last == nil { lanes.removeLast() }
        return Row(column: column, color: color, lines: lines, width: max(widthBefore, lanes.count))
    }

    private mutating func freeLane() -> Int {
        if let index = lanes.firstIndex(where: { $0 == nil }) { return index }
        lanes.append(nil)
        return lanes.count - 1
    }

    private mutating func takeColor() -> Int {
        defer { nextColor += 1 }
        return nextColor
    }
}
