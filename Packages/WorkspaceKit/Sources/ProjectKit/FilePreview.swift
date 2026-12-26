import Foundation

/// 浮层只持有三行。确认时重新走 FileOpening，不能把预览当成已打开的正文。
public enum FilePreview: Sendable {
    case lines(previous: String, current: String, next: String)
    case message(String)

    static func read(_ item: FileMatch, root: String) -> FilePreview {
        let file = root + "/" + item.path
        guard ProjectFiles.valid(item.path), !ProjectFiles.broad(root), let before = ProjectFiles.identity(file) else {
            return .message("文件已移走、无权访问或路径含链接，请刷新")
        }
        let target = item.line ?? 1
        guard target > 0 else { return .message("行号从 1 开始") }
        let limit = target == 1 ? 64 << 10 : 10 << 20
        let sample = FileViewerModel.read(file, restricted: true, limit: limit)
        guard !Task.isCancelled, ProjectFiles.identity(file) == before else { return .message("文件已变化，请刷新") }
        switch sample {
        case let .message(note): return .message(note)
        case let .text(text, truncated):
            var bytes = text.utf8[...]
            func row() -> String? {
                guard !Task.isCancelled else { return nil }
                let line = bytes.prefix { $0 != 10 }
                let part = line.prefix(512)
                bytes = bytes.dropFirst(line.count + 1)
                let content = String(decoding: part, as: UTF8.self).trimmingCharacters(in: .newlines)
                return String(content.prefix(160)) + (line.count > part.count || content.count > 160 ? "…" : "")
            }
            var previous = ""
            for number in 1..<target {
                guard let end = bytes.firstIndex(of: 10), !Task.isCancelled else {
                    return .message(truncated ? "目标行超出预览范围" : "文件只有 \(number) 行，请修改行号")
                }
                if number == target - 1 { previous = row() ?? "" }
                else { bytes = bytes[bytes.index(after: end)...] }
            }
            if truncated && target > 1 && !bytes.contains(10) { return .message("目标行超出预览范围") }
            return .lines(previous: previous, current: row() ?? "", next: row() ?? "")
        }
    }
}
