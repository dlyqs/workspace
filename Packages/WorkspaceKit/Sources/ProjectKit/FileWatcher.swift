import CoreServices
import Foundation

/// 监听目录树。系统已按目录合并事件，回调给出发生变化的目录。
final class FileWatcher: @unchecked Sendable {
    struct Event: Sendable {
        var directory: String
        /// 事件过多被系统合并，需要重新检查整棵子树。
        var isRecursive: Bool
    }

    private final class Handler {
        let body: @Sendable ([Event]) -> Void
        init(_ body: @escaping @Sendable ([Event]) -> Void) { self.body = body }
    }

    private let stream: FSEventStreamRef?

    init(paths: [String], latency: TimeInterval = 0.25, onChange: @escaping @Sendable ([Event]) -> Void) {
        // 由事件流持有回调，停止后才释放，避免回调访问已销毁的对象。
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(Handler(onChange)).toOpaque(), retain: nil,
            release: { Unmanaged<Handler>.fromOpaque($0!).release() }, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
        stream = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            let mask = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
            let events = paths.indices.map { index in
                Event(directory: paths[index].count > 1 && paths[index].hasSuffix("/") ? String(paths[index].dropLast()) : paths[index],
                      isRecursive: flags[index] & mask != 0)
            }
            Unmanaged<Handler>.fromOpaque(info!).takeUnretainedValue().body(events)
        }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, FSEventStreamCreateFlags(flags))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "app.workspace.files"))
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
