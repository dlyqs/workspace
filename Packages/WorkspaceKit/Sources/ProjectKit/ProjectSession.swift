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
    public private(set) var recentFiles: [RecentFile]
    let fileIndex: ProjectFileIndex
    @ObservationIgnored private var panels: Set<ObjectIdentifier> = []

    @ObservationIgnored private var positionTask: Task<Void, Never>?
    public private(set) var isTrusted: Bool
    public private(set) var repository: GitRepository?
    public private(set) var snapshot = GitSnapshot()
    private(set) var refsReadAt: Date?
    private(set) var fetchedAt: Date?

    func didFetch() { fetchedAt = Date() }
    public private(set) var status: GitStatus? {
        didSet {
            let changes = status?.changes ?? []
            changedPaths = Set(changes.map(\.path)).count
            conflicts = changes.count { $0.area == .conflicted }
            for observer in statusObservers.values { observer() }
        }
    }
    public private(set) var changedPaths = 0
    public private(set) var conflicts = 0
    public private(set) var refreshingStatus = false
    public private(set) var lostRepository = false
    public private(set) var isLoaded = false
    public private(set) var problem: String?
    /// 正在执行的写操作。非空时禁用其他写操作。
    public private(set) var activity: String?
    public var notice: ProjectNotice?
    public let commit = CommitModel()

    @ObservationIgnored private weak var library: ProjectLibrary?
    @ObservationIgnored private let client: GitClient?
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var watchedRoots: Set<String> = []
    @ObservationIgnored private var detectingRepository = false
    @ObservationIgnored private var detectAgain = false
    @ObservationIgnored private var pending: Refresh = []
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var operationTask: Task<Void, Never>?
    @ObservationIgnored var followUp: (@MainActor () -> Void)?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored var statusObservers: [ObjectIdentifier: () -> Void] = [:]
    @ObservationIgnored private var observers: [ObjectIdentifier: ([String], Bool) -> Void] = [:]

    public nonisolated var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }

    init(record: ProjectRecord, library: ProjectLibrary) {
        path = record.path
        var seen = Set<String>()
        recentFiles = Array((record.recentFiles ?? []).filter { ProjectFiles.valid($0.path) && $0.line > 0 && seen.insert($0.path).inserted }.prefix(30))
        fileIndex = ProjectFileIndex(root: record.path)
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

    // MARK: 文件清单与最近位置

    func attach(_ panel: ProjectWindowModel) { panels.insert(ObjectIdentifier(panel)) }
    func detach(_ panel: ProjectWindowModel) {
        panels.remove(ObjectIdentifier(panel))
        if panels.isEmpty { fileIndex.releaseCache() }
    }

    func remember(_ path: String, line: Int) {
        guard let name = ProjectFiles.relative(path, in: self.path), ProjectFiles.identity(path) != nil else { return }
        recentFiles.removeAll { $0.path == name }
        recentFiles.insert(RecentFile(path: name, line: max(1, line)), at: 0)
        if recentFiles.count > 30 { recentFiles.removeLast() }
        saveRecents()
    }

    func lastLine(_ path: String) -> Int? {
        guard let name = ProjectFiles.relative(path, in: self.path) else { return nil }
        return recentFiles.first { $0.path == name }?.line
    }

    func updatePosition(_ path: String, line: Int) {
        guard let name = ProjectFiles.relative(path, in: self.path),
              let i = recentFiles.firstIndex(where: { $0.path == name }), recentFiles[i].line != line else { return }
        recentFiles[i].line = max(1, line)
        positionTask?.cancel()
        positionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.saveRecents() }
        }
    }

    func saveRecents() {
        positionTask?.cancel()
        guard let library, let record = library.records.first(where: { $0.path == path }),
              (record.recentFiles ?? []) != recentFiles else { return }
        library.update(path) { $0.recentFiles = recentFiles }
    }

    func removeRecent(_ name: String?) {
        recentFiles.removeAll { name == nil || $0.path == name }
        saveRecents()
    }

    private func configureIndex() {
        fileIndex.configure(client: repository?.isTrusted == true ? client : nil, includeIgnored: false)
    }

    // MARK: 载入与刷新

    private func openRepository() async {
        // 同一批目录事件可能包含多个 Git 目录。串行识别，避免较早的空结果覆盖新仓库。
        guard !detectingRepository else { detectAgain = true; return }
        detectingRepository = true
        defer { detectingRepository = false }
        repeat {
            detectAgain = false
            await detectRepository()
        } while detectAgain && repository == nil
    }

    private func detectRepository() async {
        defer { isLoaded = true; configureIndex() }
        guard let client else {
            problem = "找不到可信的 Git 程序"
            watch([path])
            return
        }
        do {
            repository = try await GitRepository.open(URL(fileURLWithPath: path, isDirectory: true), client: client, trusted: isTrusted)
            if repository != nil { lostRepository = false }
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
        // 普通项目原地移除、重建 .git 时监听范围相同，保留等待派发的文件事件。
        guard watchedRoots != roots else { return }
        watchedRoots = roots
        watcher = FileWatcher(paths: roots.sorted()) { [weak self] events in
            Task { @MainActor in self?.filesChanged(events) }
        }
    }

    private func filesChanged(_ events: [FileWatcher.Event]) {
        var refresh: Refresh = []
        var directories: [String] = [], recursive = false, checkRepository = false
        for event in events {
            if let inside = repositoryPath(event.directory) {
                // 对象写入不影响显示，随后的引用变化会另行通知。
                if event.isRecursive || !(inside.hasPrefix("objects") || inside.hasPrefix("logs")) { refresh.formUnion(.all) }
            } else {
                if repository == nil, event.directory == path || event.directory.contains("/.git") { checkRepository = true }
                refresh.insert(.status)
                directories.append(event.directory)
                recursive = recursive || event.isRecursive
                tree.refresh(event.directory, recursive: event.isRecursive)
            }
        }
        if checkRepository { reopenIfNeeded() }
        fileIndex.changed(directories, recursive: recursive)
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
        let updating = refresh.contains(.status) && repository.isTrusted
        if updating { refreshingStatus = true }
        defer { if updating { refreshingStatus = false } }
        guard FileManager.default.fileExists(atPath: repository.gitDirectory.path) else {
            lostRepository = true
            // 仓库已被删除。重新识别会再次载入，不能在本次载入内等待它。
            self.repository = nil
            snapshot = GitSnapshot()
            status = nil
            Task { await openRepository() }
            return
        }
        do {
            // 同一轮中两份只读结果互不依赖。大仓库仍先显示引用，未信任时不读工作树。
            async let pendingStatus: GitStatus? = updating ? repository.status() : nil
            if refresh.contains(.refs) {
                let latest = try await repository.snapshot()
                if latest != snapshot {
                    if latest.remotes != snapshot.remotes || latest.currentRef?.upstream != snapshot.currentRef?.upstream { fetchedAt = nil }
                    snapshot = latest
                }
                refsReadAt = Date()
            }
            if var latest = try await pendingStatus {
                // 两个进程之间可能发生外部切换，避免较早的状态覆盖较新的引用。
                if refresh.contains(.refs), latest.head != snapshot.head || latest.branch != snapshot.branch {
                    latest = try await repository.status()
                }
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

    public func refresh() {
        if repository == nil {
            Task { await openRepository() }
        } else {
            schedule(.all)
        }
    }

    /// 目录内文件变化时通知。`recursive` 表示子目录也可能变化。
    func observe(_ owner: AnyObject, _ handler: @escaping (_ directories: [String], _ recursive: Bool) -> Void) {
        observers[ObjectIdentifier(owner)] = handler
    }
    func stopObserving(_ owner: AnyObject) {
        observers[ObjectIdentifier(owner)] = nil
        statusObservers[ObjectIdentifier(owner)] = nil
    }

    // MARK: 信任

    func trust() {
        guard !isTrusted else { return }
        isTrusted = true
        library?.update(path) { $0.isTrusted = true }
        repository = repository?.trusting()
        configureIndex()
        schedule(.all)
    }

    // MARK: 写操作

    /// 可以开始新的写操作。
    public var isReady: Bool { repository?.isTrusted == true && activity == nil }
    /// 没有未完成的合并或变基。
    public var canStartOperation: Bool { isReady && snapshot.operation == nil }

    /// 执行写操作并在结束后按仓库实际状态刷新，无论成功、失败或取消。
    /// 只做核对的步骤传 `refreshes: false`。
    func perform(_ title: String, checking checked: GitRepository? = nil, refreshes: Bool = true, _ body: @escaping @MainActor (GitRepository) async throws -> ProjectNotice?) {
        guard activity == nil, let repository, repository.isTrusted else { return }
        if let checked, checked.gitDirectory != repository.gitDirectory || checked.worktree != repository.worktree {
            notice = GitText.describe(GitWriteError.changed)
            return
        }
        activity = title
        notice = nil
        operationTask = Task {
            var result: ProjectNotice?
            do { result = try await body(checked ?? repository) } catch { result = GitText.describe(error) }
            if refreshes || result?.level == .attention { await reload(.all) }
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
