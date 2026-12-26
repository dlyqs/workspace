import Foundation
import GitKit

/// 行号始终来自 Git。左右并排只重排行，不重新推算任一侧的行号。
struct DiffLayout: Sendable {
    struct Pair: Sendable {
        let left: Int?
        let right: Int?
        var unified: Int { left ?? right! }
    }

    let hunks: [Int]
    let pairs: [Pair]
    let highlights: [Int: [NSRange]]
    let oldBlob: String?
    let newBlob: String?

    init(_ diff: GitDiff) {
        oldBlob = diff.oldBlob
        newBlob = diff.newBlob
        let lines = diff.lines
        var hunks = [Int](), pairs = [Pair](), highlights = [Int: [NSRange]]()
        var i = 0, remaining = 2048
        while i < lines.count {
            let start = i
            if lines[i].kind == .hunk { hunks.append(i + 1) }
            if lines[i].kind != .removed && lines[i].kind != .added {
                pairs.append(Pair(left: i, right: i))
                i += 1
                continue
            }
            while i < lines.count && lines[i].kind == .removed { i += 1 }
            let middle = i
            while i < lines.count && lines[i].kind == .added { i += 1 }
            let count = max(middle - start, i - middle)
            for n in 0..<count {
                let pair = Pair(left: start + n < middle ? start + n : nil, right: middle + n < i ? middle + n : nil)
                pairs.append(pair)
                guard let a = pair.left, let b = pair.right, remaining > 0, count <= 256,
                      lines[a].text.utf8.count <= 512, lines[b].text.utf8.count <= 512 else { continue }
                remaining -= 1
                let old = Self.tokens(lines[a].text), new = Self.tokens(lines[b].text)
                guard old.count + new.count <= 96 else { continue }
                // 以词为单位计算改动。过长、无共同词或明显错配的行保留行级背景。
                var prefix = 0
                while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
                var oldEnd = old.count, newEnd = new.count
                while oldEnd > prefix, newEnd > prefix, old[oldEnd - 1] == new[newEnd - 1] {
                    oldEnd -= 1
                    newEnd -= 1
                }
                let delta = new[prefix..<newEnd].difference(from: old[prefix..<oldEnd])
                guard !delta.isEmpty, delta.count < old.count + new.count else { continue }
                var removed = [Int](), added = [Int]()
                for edit in delta {
                    switch edit {
                    case let .remove(index, _, _): removed.append(prefix + index)
                    case let .insert(index, _, _): added.append(prefix + index)
                    }
                }
                if !removed.isEmpty { highlights[a] = Self.ranges(old, changed: removed.reversed()) }
                if !added.isEmpty { highlights[b] = Self.ranges(new, changed: added) }
            }
        }
        self.hunks = hunks
        self.pairs = pairs
        self.highlights = highlights
    }

    private static func tokens(_ line: String) -> [Substring] {
        var result = [Substring](), start = line.startIndex
        while start < line.endIndex {
            var end = line.index(after: start)
            if line[start].isASCII && (line[start].isLetter || line[start].isNumber) {
                while end != line.endIndex, line[end].isASCII, line[end].isLetter || line[end].isNumber {
                    line.formIndex(after: &end)
                }
            }
            result.append(line[start..<end])
            start = end
        }
        return result
    }

    // 相邻的改动共用一次字形查询。CollectionDifference 按逆序移除、正序插入。
    private static func ranges(_ words: [Substring], changed: [Int]) -> [NSRange] {
        var result = [NSRange]()
        var cursor = 0, offset = 0
        for index in changed {
            while cursor < index {
                offset += words[cursor].utf16.count
                cursor += 1
            }
            let length = words[index].utf16.count
            if let last = result.last, NSMaxRange(last) == offset {
                result[result.count - 1].length += length
            } else {
                result.append(NSRange(location: offset, length: length))
            }
            offset += length
            cursor += 1
        }
        return result
    }
}

struct SplitDiff: Sendable {
    let left: CodeContent
    let right: CodeContent
    let unified: [Int]
    let split: [Int]

    init(lines: [GitDiff.Line], layout: DiffLayout) {
        var old = GitDiff(), new = GitDiff(), oldMarks = [Int: [NSRange]](), newMarks = [Int: [NSRange]]()
        var split = Array(repeating: 1, count: lines.count)
        let gap = GitDiff.Line(kind: .context, text: "")
        for (row, pair) in layout.pairs.enumerated() {
            var a = pair.left.map { lines[$0] } ?? gap
            var b = pair.right.map { lines[$0] } ?? gap
            a.new = nil
            b.old = nil
            old.lines.append(a)
            new.lines.append(b)
            if let i = pair.left { split[i] = row + 1; oldMarks[row] = layout.highlights[i] }
            if let i = pair.right { split[i] = row + 1; newMarks[row] = layout.highlights[i] }
        }
        left = CodeContent(diff: old, column: .old, highlights: oldMarks)
        right = CodeContent(diff: new, column: .new, highlights: newMarks)
        unified = layout.pairs.map { $0.unified + 1 }
        self.split = split
    }
}
