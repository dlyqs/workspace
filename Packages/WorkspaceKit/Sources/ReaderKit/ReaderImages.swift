import AppKit
import ImageIO

/// 本地图片。排版时只读取尺寸，绘制到时才缩略解码。
final class ReaderImage: NSTextAttachment {
    let url: URL
    let key: String
    let size: CGSize

    /// 不是可显示的图片时返回 nil。
    init?(path: String) {
        var info = stat()
        // 管道和设备文件会让读取一直等待。
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 64 << 20 else { return nil }
        url = URL(fileURLWithPath: path)
        key = "\(path)|\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)|\(info.st_size)"
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double, let height = properties[kCGImagePropertyPixelHeight] as? Double,
              width >= 1, height >= 1, width * height <= 100_000_000 else { return nil }
        let isRotated = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        size = isRotated ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        super.init(data: nil, ofType: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

/// TextKit 1 通过单元格取得尺寸和绘制内容。
final class ReaderImageCell: NSTextAttachmentCell {
    /// 只含不可变内容。
    private nonisolated(unsafe) let source: ReaderImage

    init(_ source: ReaderImage) {
        self.source = source
        super.init()
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    override nonisolated func cellFrame(for textContainer: NSTextContainer, proposedLineFragment line: NSRect, glyphPosition position: NSPoint, characterIndex: Int) -> NSRect {
        let size = source.size, scale = min(1, max(16, line.width - 12) / size.width)
        return NSRect(x: 0, y: 0, width: (size.width * scale).rounded(), height: max(1, (size.height * scale).rounded()))
    }

    override func draw(withFrame frame: NSRect, in view: NSView?) {
        if let image = ReaderImageCache.shared.image(for: source) {
            image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            NSColor.quaternarySystemFill.setFill()
            frame.fill(using: .sourceOver)
        }
    }
}

final class ReaderImageCache: @unchecked Sendable {
    static let shared = ReaderImageCache()
    static let didLoad = Notification.Name("ReaderImageLoaded")
    static let limit = 64 << 20
    private static let longestSide = 2000.0

    private let cache = NSCache<NSString, NSImage>()
    private let queue = DispatchQueue(label: "app.workspace.reader-images", qos: .userInitiated)
    private let lock = NSLock()
    private var pending: Set<String> = []

    private init() { cache.totalCostLimit = Self.limit }

    func image(for attachment: ReaderImage) -> NSImage? {
        let key = attachment.key, url = attachment.url, size = attachment.size
        if let image = cache.object(forKey: key as NSString) { return image }
        guard lock.withLock({ pending.insert(key).inserted }) else { return nil }
        queue.async { [self] in
            let (image, cost) = Self.decode(url, size: size)
            cache.setObject(image, forKey: key as NSString, cost: cost)
            _ = lock.withLock { pending.remove(key) }
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didLoad, object: nil) }
        }
        return nil
    }

    private static func decode(_ url: URL, size: CGSize) -> (NSImage, Int) {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: min(longestSide, max(size.width, size.height)),
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            // 文件头完好但内容损坏。
            return (NSImage(systemSymbolName: "photo.badge.exclamationmark", accessibilityDescription: "图片已损坏") ?? NSImage(), 1024)
        }
        return (NSImage(cgImage: image, size: size), image.bytesPerRow * image.height)
    }
}
