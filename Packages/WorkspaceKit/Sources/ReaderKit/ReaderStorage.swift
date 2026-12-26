import AppKit

/// 只读阅读器只做整篇替换或在末尾追加。将属性按渲染批次保存，
/// 避免 NSTextStorage 扩容时在主线程复制之前所有段落和表格的属性。
final class ReaderStorage: NSTextStorage {
    private struct Part {
        let start: Int
        let text: NSMutableAttributedString
    }
    private var parts: [Part] = []
    private var plain: NSString = ""
    private var count = 0
    override var string: String { plain as String }
    override var fixesAttributesLazily: Bool { true }
    override var length: Int { count }

    func appendPart(_ text: NSAttributedString) {
        guard text.length > 0 else { return }
        let end = count
        parts.append(Part(start: end, text: NSMutableAttributedString(attributedString: text)))
        plain = plain.appending(text.string) as NSString
        count += text.length
        edited([.editedCharacters, .editedAttributes], range: NSRange(location: end, length: 0), changeInLength: text.length)
    }

    /// 大文档的表格、段落和链接数量可达数十万。让 AppKit 在主线程逐批释放。
    private final class Retired: @unchecked Sendable {
        var parts: [Part]
        init(_ parts: [Part]) { self.parts = parts }
    }

    private static func retire(_ parts: [Part]) {
        guard parts.count > 4 else { return }
        let queue = Retired(parts)
        Task { @MainActor in
            while !queue.parts.isEmpty {
                queue.parts.removeLast()
                await Task.yield()
            }
        }
    }

    deinit { Self.retire(parts) }

    func reset() {
        Self.retire(parts)
        let old = count
        plain = ""
        count = 0
        parts = []
        edited([.editedCharacters, .editedAttributes], range: NSRange(location: 0, length: old), changeInLength: -old)
    }

    private func partIndex(_ index: Int) -> Int {
        var l = 0, r = parts.count
        while l < r {
            let mid = (l + r) / 2
            if parts[mid].start <= index { l = mid + 1 } else { r = mid }
        }
        return max(0, l - 1)
    }

    override func attributes(at location: Int, effectiveRange range: NSRangePointer?) -> [NSAttributedString.Key: Any] {
        let part = parts[partIndex(location)]
        let result = part.text.attributes(at: location - part.start, effectiveRange: range)
        range?.pointee.location += part.start
        return result
    }

    override func setAttributes(_ attrs: [NSAttributedString.Key: Any]?, range: NSRange) {
        guard range.length > 0 else { return }
        for part in parts[partIndex(range.location)...] {
            if part.start >= NSMaxRange(range) { break }
            var local = NSIntersectionRange(range, NSRange(location: part.start, length: part.text.length))
            local.location -= part.start
            part.text.setAttributes(attrs, range: local)
        }
        edited(.editedAttributes, range: range, changeInLength: 0)
    }

    // NSTextStorage 的基础接口，阅读器自身不走任意位置编辑。
    override func replaceCharacters(in range: NSRange, with str: String) {
        let merged = NSMutableAttributedString()
        for part in parts { merged.append(part.text) }
        merged.replaceCharacters(in: range, with: str)
        parts = merged.length > 0 ? [Part(start: 0, text: merged)] : []
        count = merged.length
        plain = merged.string as NSString
        edited(.editedCharacters, range: range, changeInLength: str.utf16.count - range.length)
    }
}
