import Foundation
import Observation

/// 按需加载的目录树。只读取已展开的目录。
@MainActor @Observable
public final class FileTreeModel {
    struct Entry: Equatable, Sendable {
        var path: String
        var isDirectory: Bool
        var isLink: Bool
        var name: String { (path as NSString).lastPathComponent }
    }

    struct Row: Identifiable, Equatable {
        var entry: Entry
        var depth: Int
        var isExpanded: Bool
        var id: String { entry.path }
    }

    private(set) var rows: [Row] = []
    private(set) var isUnreadable = false
    var selection: String?
    /// 需要滚动到的行，界面处理后清除。
    var revealed: String?
    @ObservationIgnored private let root: String
    @ObservationIgnored private var children: [String: [Entry]] = [:]
    @ObservationIgnored private(set) var expanded: Set<String>
    @ObservationIgnored private var loading: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var onExpansionChange: (([String]) -> Void)?

    init(root: String, expanded: [String]) {
        self.root = root
        self.expanded = Set(expanded)
    }

    func start() async {
        await load(root)
        // 由浅到深，父目录已不存在时其子目录不会显示。
        for path in expanded.sorted() { await load(path) }
    }

    func toggle(_ path: String) {
        if expanded.remove(path) != nil {
            rebuild()
        } else {
            expanded.insert(path)
            Task { await load(path) }
        }
        onExpansionChange?(expanded.sorted())
    }

    /// 只重新读取已加载过的目录。
    func refresh(_ directory: String, recursive: Bool) {
        let affected = recursive ? children.keys.filter { $0 == directory || $0.hasPrefix(directory + "/") || directory.hasPrefix($0 + "/") }
            : children.keys.filter { $0 == directory }
        for path in affected { Task { await load(path) } }
    }

    /// 展开上级目录并选中文件。
    func reveal(_ path: String) async {
        guard path.hasPrefix(root + "/") else { return }
        var directory = root
        for part in path.dropFirst(root.count + 1).split(separator: "/").dropLast() {
            directory += "/" + part
            expanded.insert(directory)
            if children[directory] == nil { await load(directory) }
        }
        rebuild()
        selection = path
        revealed = path
        onExpansionChange?(expanded.sorted())
    }

    private func load(_ directory: String) async {
        // 同一目录依次读取，较早的结果不会覆盖较新的。
        let previous = loading[directory]
        let task = Task {
            await previous?.value
            apply(await Task.detached(priority: .userInitiated) { Self.read(directory) }.value, to: directory)
        }
        loading[directory] = task
        await task.value
        if loading[directory] == task { loading[directory] = nil }
    }

    private func apply(_ entries: [Entry]?, to directory: String) {
        if directory == root { isUnreadable = entries == nil }
        if children[directory] == entries, entries != nil { rebuild(); return }
        children[directory] = entries
        rebuild()
    }

    nonisolated static func read(_ directory: String) -> [Entry]? {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: directory, isDirectory: true), includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return nil }
        let entries = urls.compactMap { url -> Entry? in
            let name = url.lastPathComponent
            guard name != ".git", name != ".DS_Store" else { return nil }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            // 不展开符号链接，避免循环和越出项目目录。
            return Entry(path: directory == "/" ? "/\(name)" : "\(directory)/\(name)",
                         isDirectory: values?.isDirectory ?? false, isLink: values?.isSymbolicLink ?? false)
        }
        return entries.sorted {
            $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func rebuild() {
        var result: [Row] = []
        func add(_ directory: String, _ depth: Int) {
            for entry in children[directory] ?? [] {
                let isExpanded = entry.isDirectory && expanded.contains(entry.path)
                result.append(Row(entry: entry, depth: depth, isExpanded: isExpanded))
                if isExpanded { add(entry.path, depth + 1) }
            }
        }
        add(root, 0)
        if result != rows { rows = result }
    }
}
