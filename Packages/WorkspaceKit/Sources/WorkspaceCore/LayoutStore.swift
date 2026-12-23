import CoreGraphics
import Foundation

/// 布局文件。第 2 版写入新文件，第 1 版的 `layout.json` 只读取一次，不改动。
public struct LayoutStore: Sendable {
    private let file: JSONFile<WorkspaceLayout>
    private let legacy: URL?

    public init(url: URL, legacy: URL? = nil) {
        file = JSONFile(url: url, version: 2)
        self.legacy = legacy
    }

    public init(paths: AppPaths) { self.init(url: paths.layoutFile, legacy: paths.legacyLayoutFile) }

    /// 没有可用的布局时返回 nil。
    public func load() -> WorkspaceLayout? {
        switch file.load() {
        case let .loaded(layout): return layout.validated()
        case .quarantined: return nil
        case .missing: return legacy.flatMap { try? Data(contentsOf: $0) }.flatMap(LegacyLayout.convert)
        }
    }

    public func save(_ layout: WorkspaceLayout) throws { try file.save(layout) }
}

/// 第 1 版布局：每个 macOS 窗口一棵分屏树，没有标签页。
private struct LegacyLayout: Decodable {
    struct Window: Decodable {
        var id: UUID
        var root: LayoutNode
        var focused: UUID
        var zoomed: UUID?
        var frame: CGRect?
    }
    struct Envelope: Decodable { var version: Int; var value: LegacyLayout }

    var windows: [Window]

    /// 原来的每个 macOS 窗口变成一个标签页。旧文件不可读时返回 nil，不影响启动。
    static func convert(_ data: Data) -> WorkspaceLayout? {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.version == 1,
              let last = envelope.value.windows.last else { return nil }
        let tabs = envelope.value.windows.map { old in
            var tab = TabLayout(id: old.id)
            tab.root = old.root
            tab.focused = old.focused
            tab.zoomed = old.zoomed
            return tab
        }
        // 旧版以最后一个窗口作为当前窗口。
        var window = WindowLayout(tab: tabs[0], frame: last.frame)
        window.tabs = tabs
        window.activeTab = last.id
        var layout = WorkspaceLayout()
        layout.windows = [window]
        layout = layout.validated()
        return layout.windows.isEmpty ? nil : layout
    }
}
