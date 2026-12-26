import Foundation
import Observation
import WorkspaceCore

/// 单个账号行。各行独立观察，刷新一个账号不会使其他行重绘。
@MainActor @Observable
public final class AccountRowModel: Identifiable {
    public nonisolated let id: UUID
    public internal(set) var state: AccountState
    public internal(set) var history: [QuotaSample] = []
    /// 正在查看用量趋势。
    public internal(set) var showsTrend = false

    private(set) var showsProgress = false
    @ObservationIgnored private var progress: Task<Void, Never>?

    init(_ state: AccountState) {
        id = state.id
        self.state = state
        updateProgress()
    }

    func updateProgress() {
        progress?.cancel()
        showsProgress = false
        guard state.status.isBusy else { progress = nil; return }
        let deadline = ContinuousClock.now + .milliseconds(120)
        progress = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            if !Task.isCancelled { self?.showsProgress = true }
        }
    }
}

@MainActor @Observable
public final class AccountsModel {
    public struct Section: Identifiable {
        public let service: AccountService
        public let rows: [AccountRowModel]
        /// 已登录但读不出额度的本机客户端。
        public let notices: [LocalClientState]
        public nonisolated var id: AccountService { service }
    }

    public private(set) var sections: [Section] = []
    public private(set) var order = AccountOrder.added
    public private(set) var isSigningIn = false
    public private(set) var isRefreshingAll = false
    public private(set) var message: String?
    public private(set) var historyUnavailable = false
    /// 还没有任何结果可显示，此时不能说没有账号。
    public private(set) var isDiscovering = true
    /// 用户移除过的本机账号，可重新加入。
    public private(set) var hasIgnored = false
    /// 等待确认解绑或清除历史的账号。
    public var removing: AccountState?
    public var clearing: AccountState?
    public var renaming: AccountState?
    public var confirmingSignIn: AccountService?
    public var draftAlias = ""

    public let connectedServices: [AccountService]
    @ObservationIgnored public let store: AccountStore
    @ObservationIgnored private let openURL: @Sendable (URL) async -> Void
    @ObservationIgnored private var rows: [UUID: AccountRowModel] = [:]
    @ObservationIgnored private var states: [AccountState] = []
    @ObservationIgnored private var clients: [LocalClientState] = []
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var login: Task<Void, Never>?
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var schedule: Task<Void, Never>?
    @ObservationIgnored private var visiblePanels: Set<ObjectIdentifier> = []

    public init(store: AccountStore, services: [AccountService], openURL: @escaping @Sendable (URL) async -> Void) {
        self.store = store
        self.openURL = openURL
        connectedServices = AccountService.allCases.filter(services.contains)
        observation = Task { [weak self] in
            for await update in await store.updates() {
                self?.apply(update.accounts, clients: update.clients)
                let unavailable = await store.historyUnavailable
                if self?.historyUnavailable != unavailable { self?.historyUnavailable = unavailable }
            }
        }
    }

    public var isEmpty: Bool { sections.isEmpty }

    // MARK: 操作

    /// 凭据存储方式需要说明的服务先征得同意。
    public func requestAdd(_ service: AccountService) {
        if AccountText.signInNotice(service) == nil { add(service) } else { confirmingSignIn = service }
    }

    public func add(_ service: AccountService) {
        runLogin(service) { [store, openURL] in try await store.add(service, openURL: openURL) }
    }
    public func reauthorize(_ account: AccountState) {
        runLogin(account.record.service) { [store, openURL] in try await store.reauthorize(account.id, openURL: openURL) }
    }
    public func cancelLogin() { login?.cancel() }
    public func refresh(_ id: UUID) { Task { await store.refresh(id); reschedule() } }
    public func refreshAll() {
        guard !isRefreshingAll else { return }
        isRefreshingAll = true
        Task {
            await store.refreshAll()
            // 最后一次推送有可能还在主线程队列里。只取排序依据，不回写单行数据。
            let result = await store.accounts
            if Set(result.map(\.id)) == Set(rows.keys) { arrange(ranking: result) }
            isRefreshingAll = false
            reschedule()
        }
    }
    public func dismissMessage() { message = nil }
    /// 用户同意后读取桌面应用的登录，此时系统会弹出钥匙串授权。
    public func allow(_ client: LocalClient) { Task { await store.sync(client.service, consenting: client); reschedule() } }

    public func restoreIgnored() {
        Task { do { try await store.restoreIgnored() } catch { message = "无法更新账号列表，请检查磁盘空间后重试" } }
    }

    public func remove(_ id: UUID) {
        Task { do { try await store.remove(id) } catch { message = "无法更新账号列表，请检查磁盘空间后重试" } }
    }

    public func beginRename(_ account: AccountState) {
        draftAlias = account.record.alias ?? ""
        renaming = account
    }

    public func commitRename(_ id: UUID) {
        Task { [draftAlias] in
            do { try await store.rename(id, alias: draftAlias) } catch { message = "无法保存别名，请检查磁盘空间后重试" }
        }
    }

    public func clearHistory(_ id: UUID) {
        Task {
            do {
                try await store.clearHistory(id)
                rows[id]?.history = []
            } catch { message = "无法清除历史，请稍后重试" }
        }
    }

    public func setTrend(_ shown: Bool, for row: AccountRowModel) {
        row.showsTrend = shown
        if shown { loadHistory(row) }
    }

    public func setOrder(_ order: AccountOrder) {
        self.order = order
        arrange()
    }

    // MARK: 本机登录

    /// 持续留意本机客户端的登录变化，换号后自动加入新账号。只比较几个本地文件，没有变化就不读取额度。
    public func watchLocalLogins() {
        guard !store.sources.isEmpty else { return }
        watch?.cancel()
        let isVisible = !visiblePanels.isEmpty
        watch = Task { [weak self, store] in
            // 启动时先让窗口就绪。
            if !isVisible { try? await Task.sleep(for: .seconds(3)) }
            while !Task.isCancelled {
                await store.syncChanged()
                guard self != nil else { return }
                let interval: Duration = isVisible ? .seconds(5) : .seconds(60)
                do { try await Task.sleep(for: interval, tolerance: interval / 5) } catch { return }
            }
        }
    }

    // MARK: 自动刷新

    /// 定时刷新只在至少一个账号面板可见时运行。
    public func setVisible(_ visible: Bool, panel: AnyObject) {
        let wasVisible = !visiblePanels.isEmpty
        if visible { visiblePanels.insert(ObjectIdentifier(panel)) } else { visiblePanels.remove(ObjectIdentifier(panel)) }
        if visiblePanels.isEmpty != wasVisible { return }
        if watch != nil { watchLocalLogins() }
        reschedule()
    }

    /// 唤醒、手动刷新或登录后重新计算。多次触发只保留一个任务，同账号请求由存储层合并。
    public func reschedule() {
        schedule?.cancel()
        guard !visiblePanels.isEmpty else { schedule = nil; return }
        schedule = Task { [store] in
            while !Task.isCancelled {
                let next = await store.refreshDue()
                guard let next else { return }
                // 至少间隔一分钟，避免异常数据造成连续请求。
                let delay = min(max(next.timeIntervalSinceNow, 60), RefreshPolicy.interval)
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
    }

    var isScheduled: Bool { schedule != nil }

    // MARK: 内部

    func apply(_ states: [AccountState], clients: [LocalClientState] = []) {
        let loginChanged = order == .added && self.states.filter { !$0.clients.isEmpty }.map(\.id)
            != states.filter { !$0.clients.isEmpty }.map(\.id)
        self.states = states
        self.clients = clients
        let discovering = states.isEmpty && clients.contains(where: \.isReading), ignored = clients.contains(where: \.isIgnored)
        if isDiscovering != discovering { isDiscovering = discovering }
        if hasIgnored != ignored { hasIgnored = ignored }
        let ids = Set(states.map(\.id))
        rows = rows.filter { ids.contains($0.key) }
        for state in states {
            guard let row = rows[state.id] else { rows[state.id] = AccountRowModel(state); continue }
            guard row.state != state else { continue }
            let hasNewData = row.state.snapshot != state.snapshot
            let busyChanged = row.state.status.isBusy != state.status.isBusy
            row.state = state
            if busyChanged { row.updateProgress() }
            if hasNewData, row.showsTrend { loadHistory(row) }
        }
        // 局部刷新结束和定时检查都不重新排序，保留菜单与键盘所在的行。
        if loginChanged || ids != Set(sections.flatMap { $0.rows.map(\.id) }) {
            arrange()
        } else if notices != sections.flatMap(\.notices) {
            arrange(keepOrder: true)
        }
    }

    /// 授权提示显示期间保留该条目，避免界面跳动。
    private var notices: [LocalClientState] {
        AccountService.allCases.flatMap { service in clients.filter { $0.client.service == service && $0.needsAttention } }
    }

    private func arrange(ranking: [AccountState]? = nil, keepOrder: Bool = false) {
        let now = Date()
        let arranged = AccountService.allCases.compactMap { service -> Section? in
            let accounts = keepOrder
                ? sections.first(where: { $0.service == service })?.rows.map(\.state) ?? []
                : order.sorted((ranking ?? states).filter { $0.record.service == service }, now: now)
            let notices = notices.filter { $0.client.service == service }
            return accounts.isEmpty && notices.isEmpty ? nil
                : Section(service: service, rows: accounts.compactMap { rows[$0.id] }, notices: notices)
        }
        // 顺序未变时不赋值，否则整个列表都会重新计算。
        guard arranged.map({ $0.rows.map(\.id) }) != sections.map({ $0.rows.map(\.id) })
            || arranged.map(\.notices) != sections.map(\.notices) else { return }
        sections = arranged
    }

    private func loadHistory(_ row: AccountRowModel) {
        Task { row.history = await store.history(row.id) }
    }

    private func runLogin<Value: Sendable>(_ service: AccountService, _ body: @escaping @Sendable () async throws -> Value) {
        guard !isSigningIn else { return }
        isSigningIn = true
        message = nil
        login = Task {
            do { _ = try await body() } catch is CancellationError {} catch {
                message = (error as? AccountFailure).map { AccountText.failure($0, service: service) }
                    ?? "无法保存账号，请检查磁盘空间后重试"
            }
            isSigningIn = false
            reschedule()
        }
    }
}
