import Foundation
import GitKit
import Observation

/// 操作结果或需要处理的问题。
public struct ProjectNotice {
    public enum Level { case success, attention, problem }
    public var level: Level
    public var title: String
    public var details: String?
    public var recovery: (title: String, perform: @MainActor () -> Void)?

    init(_ level: Level, _ title: String, details: String? = nil, recovery: (title: String, perform: @MainActor () -> Void)? = nil) {
        self.level = level
        self.title = title
        self.details = details
        self.recovery = recovery
    }
}

/// 一个项目的目录与仓库状态。同一项目的所有窗口和面板共用。
@MainActor @Observable
public final class ProjectSession: Identifiable {
    struct Refresh: OptionSet {
        let rawValue: Int
        static let refs = Refresh(rawValue: 1), status = Refresh(rawValue: 2)
        static let all: Refresh = [.refs, .status]
    }

    public let path: String
    public let tree: FileTreeModel
    public private(set) var isTrusted: Bool
    public private(set) var repository: GitRepository?
    public private(set) var snapshot = GitSnapshot()
    public private(set) var status: GitStatus?
    public private(set) var isLoaded = false
    public private(set) var problem: String?
    /// 正在执行的写操作。非空时禁用其他写操作。
    public private(set) var activity: String?
    public var notice: ProjectNotice?
    public let commit = CommitModel()

    @ObservationIgnored private weak var library: ProjectLibrary?
    @ObservationIgnored private let client: GitClient?
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var pending: Refresh = []
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var operationTask: Task<Void, Never>?
    @ObservationIgnored var followUp: (@MainActor () -> Void)?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [ObjectIdentifier: ([String], Bool) -> Void] = [:]

    public nonisolated var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }

    init(record: ProjectRecord, library: ProjectLibrary) {
        path = record.path
        isTrusted = record.isTrusted
        self.library = library
        client = library.client
        tree = FileTreeModel(root: record.path, expanded: record.expanded)
        tree.onExpansionChange = { [weak library, path] expanded in
            library?.update(path) { $0.expanded = Array(expanded.prefix(500)) }
        }
        Task { await tree.start() }
        Task { await openRepository() }
    }

    // MARK: 载入与刷新

    func openRepository() async {
        defer { isLoaded = true }
        guard let client else {
            problem = "找不到可信的 Git 程序"
            watch([path])
            return
        }
        do {
            repository = try await GitRepository.open(URL(fileURLWithPath: path, isDirectory: true), client: client, trusted: isTrusted)
            problem = nil
        } catch {
            repository = nil
            problem = GitText.describe(error).title
        }
        if repository == nil { snapshot = GitSnapshot(); status = nil }
        // 关联工作树的引用保存在主仓库中。
        let extra = repository.map { [$0.gitDirectory.path, $0.commonDirectory.path, $0.worktree.path] } ?? []
        watch([path] + extra)
        await reload(.all)
    }

    private func watch(_ paths: [String]) {
        let unique = Set(paths)
        let roots = unique.filter { path in !unique.contains { $0 != path && path.hasPrefix($0 + "/") } }
        watcher = FileWatcher(paths: roots.sorted()) { [weak self] events in
            Task { @MainActor in self?.filesChanged(events) }
        }
    }

    private func filesChanged(_ events: [FileWatcher.Event]) {
        var refresh: Refresh = []
        var directories: [String] = [], recursive = false
        for event in events {
            if let inside = repositoryPath(event.directory) {
                // 对象写入不影响显示，随后的引用变化会另行通知。
                if event.isRecursive || !(inside.hasPrefix("objects") || inside.hasPrefix("logs")) { refresh.formUnion(.all) }
            } else {
                if repository == nil, event.directory == path || event.directory.contains("/.git") { reopenIfNeeded() }
                refresh.insert(.status)
                directories.append(event.directory)
                recursive = recursive || event.isRecursive
                tree.refresh(event.directory, recursive: event.isRecursive)
            }
        }
        if !directories.isEmpty { observers.values.forEach { $0(directories, recursive) } }
        schedule(refresh)
    }

    /// 位于仓库元数据目录内时返回相对路径。
    private func repositoryPath(_ path: String) -> String? {
        guard let repository else { return nil }
        for root in [repository.gitDirectory.path, repository.commonDirectory.path] {
            if path == root { return "" }
            if path.hasPrefix(root + "/") { return String(path.dropFirst(root.count + 1)) }
        }
        return nil
    }

    private func reopenIfNeeded() {
        guard isLoaded, FileManager.default.fileExists(atPath: path + "/.git") else { return }
        Task { await openRepository() }
    }

    /// 合并短时间内的多次变化。连续写入时降低频率，避免持续占用 CPU。
    func schedule(_ refresh: Refresh) {
        pending.formUnion(refresh)
        guard refreshTask == nil, !pending.isEmpty else { return }
        refreshTask = Task { [weak self] in
            while let self, !self.pending.isEmpty {
                let start = ContinuousClock.now
                await self.reload(self.pending)
                let cost = ContinuousClock.now - start
                try? await Task.sleep(for: max(.milliseconds(300), cost * 4))
            }
            self?.refreshTask = nil
        }
    }

    /// 依次执行，返回时显示的状态不早于调用时刻。
    func reload(_ refresh: Refresh) async {
        pending.subtract(refresh)
        let previous = reloadTask
        let task = Task {
            await previous?.value
            await load(refresh)
        }
        reloadTask = task
        await task.value
    }

    private func load(_ refresh: Refresh) async {
        guard let repository else { return }
        guard FileManager.default.fileExists(atPath: repository.gitDirectory.path) else {
            // 仓库已被删除。重新识别会再次载入，不能在本次载入内等待它。
            self.repository = nil
            snapshot = GitSnapshot()
            status = nil
            Task { await openRepository() }
            return
        }
        do {
            // 状态需要读取全部受控文件，先显示引用。
            if refresh.contains(.refs) {
                let latest = try await repository.snapshot()
                if latest != snapshot { snapshot = latest }
            }
            if refresh.contains(.status), repository.isTrusted {
                let latest = try await repository.status()
                if latest != status {
                    status = latest
                    commit.reconcile(latest)
                }
            }
            problem = nil
        } catch {
            problem = GitText.describe(error).title
        }
    }

    public func refresh() { schedule(.all) }

    /// 目录内文件变化时通知。`recursive` 表示子目录也可能变化。
    func observe(_ owner: AnyObject, _ handler: @escaping (_ directories: [String], _ recursive: Bool) -> Void) {
        observers[ObjectIdentifier(owner)] = handler
    }
    func stopObserving(_ owner: AnyObject) { observers[ObjectIdentifier(owner)] = nil }

    // MARK: 信任

    func trust() {
        guard !isTrusted else { return }
        isTrusted = true
        library?.update(path) { $0.isTrusted = true }
        repository = repository?.trusting()
        schedule(.all)
    }

    // MARK: 写操作

    /// 可以开始新的写操作。
    public var isReady: Bool { repository?.isTrusted == true && activity == nil }
    /// 没有未完成的合并或变基。
    public var canStartOperation: Bool { isReady && snapshot.operation == nil }

    /// 执行写操作并在结束后按仓库实际状态刷新，无论成功、失败或取消。
    /// 只做核对的步骤传 `refreshes: false`。
    func perform(_ title: String, refreshes: Bool = true, _ body: @escaping @MainActor (GitRepository) async throws -> ProjectNotice?) {
        guard activity == nil, let repository, repository.isTrusted else { return }
        activity = title
        notice = nil
        operationTask = Task {
            var result: ProjectNotice?
            do { result = try await body(repository) } catch { result = GitText.describe(error) }
            if refreshes { await reload(.all) }
            notice = result
            activity = nil
            operationTask = nil
            // 确认框在本步骤完全结束后出现，否则立即确认会因仍在执行而被忽略。
            let next = followUp
            followUp = nil
            next?()
        }
    }

    func updateActivity(_ title: String) { if activity != nil { activity = title } }
    public func cancelOperation() { operationTask?.cancel() }
    /// 供测试等待当前写操作结束。
    func finishOperation() async { await operationTask?.value }

    /// Git 相对路径对应的完整路径。
    func absolutePath(_ relative: String) -> String { (repository?.worktree.path ?? path) + "/" + relative }
}
