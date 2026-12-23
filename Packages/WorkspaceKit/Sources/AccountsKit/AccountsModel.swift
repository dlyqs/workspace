import Foundation
import Observation
import WorkspaceCore

/// 单个账号行。各行独立观察，刷新一个账号不会使其他行重绘。
@MainActor @Observable
public final class AccountRowModel: Identifiable {
    public nonisolated let id: UUID
    public internal(set) var state: AccountState
    public internal(set) var history: [QuotaSample] = []
    public internal(set) var isExpanded = false

    init(_ state: AccountState) { id = state.id; self.state = state }
}

@MainActor @Observable
public final class AccountsModel {
    public struct Section: Identifiable {
        public let service: AccountService
        public let rows: [AccountRowModel]
        public nonisolated var id: AccountService { service }
    }

    public private(set) var sections: [Section] = []
    public private(set) var order = AccountOrder.added
    public private(set) var isSigningIn = false
    public private(set) var message: String?
    public private(set) var historyUnavailable = false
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
    @ObservationIgnored private var login: Task<Void, Never>?
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var schedule: Task<Void, Never>?
    @ObservationIgnored private var visiblePanels: Set<ObjectIdentifier> = []

    public init(store: AccountStore, services: [AccountService], openURL: @escaping @Sendable (URL) async -> Void) {
        self.store = store
        self.openURL = openURL
        connectedServices = AccountService.allCases.filter(services.contains)
        observation = Task { [weak self] in
            for await states in await store.updates() {
                self?.apply(states)
                let unavailable = await store.historyUnavailable
                if self?.historyUnavailable != unavailable { self?.historyUnavailable = unavailable }
            }
        }
    }

    public var isEmpty: Bool { sections.isEmpty }
    public var blockedServices: [AccountService] { AccountService.allCases.filter { !connectedServices.contains($0) } }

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
    public func refreshAll() { Task { await store.refreshAll(); reschedule() } }
    public func dismissMessage() { message = nil }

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

    public func toggle(_ row: AccountRowModel) {
        row.isExpanded.toggle()
        if row.isExpanded { loadHistory(row) }
    }

    public func setOrder(_ order: AccountOrder) {
        self.order = order
        arrange()
    }

    // MARK: 自动刷新

    /// 只在至少一个账号面板可见时运行，隐藏后没有任何计时任务。
    public func setVisible(_ visible: Bool, panel: AnyObject) {
        let wasVisible = !visiblePanels.isEmpty
        if visible { visiblePanels.insert(ObjectIdentifier(panel)) } else { visiblePanels.remove(ObjectIdentifier(panel)) }
        if visiblePanels.isEmpty != wasVisible { return }
        reschedule()
    }

    /// 唤醒、手动刷新或登录后重新计算。多次触发只保留一个任务，同账号请求由存储层合并。
    public func reschedule() {
        schedule?.cancel()
        guard !visiblePanels.isEmpty else { schedule = nil; return }
        schedule = Task { [weak self, store] in
            while !Task.isCancelled {
                let next = await store.refreshDue()
                self?.arrange()
                guard let next else { return }
                // 至少间隔一分钟，避免异常数据造成连续请求。
                let delay = min(max(next.timeIntervalSinceNow, 60), RefreshPolicy.interval)
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
    }

    var isScheduled: Bool { schedule != nil }

    // MARK: 内部

    func apply(_ states: [AccountState]) {
        self.states = states
        let ids = Set(states.map(\.id))
        rows = rows.filter { ids.contains($0.key) }
        for state in states {
            guard let row = rows[state.id] else { rows[state.id] = AccountRowModel(state); continue }
            guard row.state != state else { continue }
            let hasNewData = row.state.snapshot != state.snapshot
            row.state = state
            if hasNewData, row.isExpanded { loadHistory(row) }
        }
        // 刷新期间不重排，避免行在用户点击时移动。
        if !states.contains(where: { $0.status == .refreshing }) || ids != Set(sections.flatMap { $0.rows.map(\.id) }) { arrange() }
    }

    private func arrange() {
        let now = Date()
        let arranged = AccountService.allCases.compactMap { service -> Section? in
            let accounts = order.sorted(states.filter { $0.record.service == service }, now: now)
            return accounts.isEmpty ? nil : Section(service: service, rows: accounts.compactMap { rows[$0.id] })
        }
        // 顺序未变时不赋值，否则整个列表都会重新计算。
        guard arranged.map({ $0.rows.map(\.id) }) != sections.map({ $0.rows.map(\.id) }) else { return }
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
