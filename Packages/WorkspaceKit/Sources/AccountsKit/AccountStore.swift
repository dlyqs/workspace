import Foundation
import WorkspaceCore

/// 管理全部服务的账号绑定、刷新和本地历史。
/// 登录串行，同一账号同时只有一个请求，全局最多两个。
public actor AccountStore {
    private struct Index: Codable, Sendable { var salt: String; var records: [AccountRecord] }

    private static let maximumConcurrency = 2

    private let paths: AppPaths
    private let providers: [AccountService: any AccountProvider]
    private let file: JSONFile<Index>
    private let database: SnapshotDatabase?
    private let now: @Sendable () -> Date
    private let salt: String
    private var states: [AccountState] = []
    private var refreshes: [UUID: Task<Void, Never>] = [:]
    /// 绑定代次。重新授权或解绑后，旧代次的结果一律丢弃。
    private var generations: [UUID: Int] = [:]
    private var loginInProgress = false
    private var running = 0
    private var queue: [CheckedContinuation<Void, Never>] = []
    private var observers: [UUID: AsyncStream<[AccountState]>.Continuation] = [:]
    /// 历史无法写入时为 true。额度仍可刷新，只是重启后不保留。
    public private(set) var historyUnavailable: Bool

    public init(paths: AppPaths, providers: [any AccountProvider], now: @escaping @Sendable () -> Date = { Date() }) {
        self.paths = paths
        self.providers = Dictionary(uniqueKeysWithValues: providers.map { ($0.service, $0) })
        self.now = now
        file = JSONFile(url: paths.accountsFile, version: 1)
        let database = try? SnapshotDatabase(url: paths.accountsDatabase)
        self.database = database
        historyUnavailable = database == nil
        if case let .loaded(index) = file.load() {
            salt = index.salt
            states = index.records.map { record in
                let snapshot = record.identity.flatMap { try? database?.snapshot(account: record.id, digest: $0.digest) }
                return AccountState(record: record, snapshot: snapshot)
            }
        } else {
            salt = UUID().uuidString
        }
    }

    public var accounts: [AccountState] { states }

    public func updates() -> AsyncStream<[AccountState]> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            observers[id] = continuation
            continuation.yield(states)
            continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
        }
    }

    public nonisolated func home(for id: UUID, service: AccountService) -> URL {
        paths.accountsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
            .appendingPathComponent(providers[service]?.directoryName ?? service.rawValue, isDirectory: true)
    }

    // MARK: 绑定

    /// 新增账号。只有登录成功且身份不重复才写入索引。
    @discardableResult
    public func add(_ service: AccountService, openURL: @escaping @Sendable (URL) async -> Void) async throws -> UUID {
        guard let provider = providers[service] else { throw AccountFailure.serviceUnavailable }
        try beginLogin()
        defer { loginInProgress = false }

        let record = AccountRecord(service: service, createdAt: now())
        states.append(AccountState(record: record, status: .signingIn))
        publish()
        do {
            let reading = try await provider.signIn(home: home(for: record.id, service: service), openURL: openURL)
            let identity = identity(of: reading, service: service)
            if let existing = states.first(where: { $0.id != record.id && $0.record.identity?.digest == identity.digest }) {
                throw AccountFailure.duplicateAccount(existing.id)
            }
            update(record.id) { $0.record.identity = identity }
            try save()
            accept(reading, for: record.id)
            return record.id
        } catch {
            states.removeAll { $0.id == record.id }
            publish()
            await discard(record)
            throw translated(error, provider)
        }
    }

    /// 在原目录重新授权。换成其他账号时冻结写入，旧数据保持不变。
    public func reauthorize(_ id: UUID, openURL: @escaping @Sendable (URL) async -> Void) async throws {
        guard let state = state(id), let expected = state.record.identity else { return }
        guard let provider = providers[state.record.service] else { throw AccountFailure.serviceUnavailable }
        try beginLogin()
        defer { loginInProgress = false }
        generations[id, default: 0] += 1
        update(id) { $0.status = .signingIn }
        await refreshes[id]?.value
        do {
            let reading = try await provider.signIn(home: home(for: id, service: state.record.service), openURL: openURL)
            guard identity(of: reading, service: state.record.service).digest == expected.digest else {
                throw AccountFailure.identityChanged
            }
            accept(reading, for: id)
        } catch {
            let error = translated(error, provider)
            update(id) { $0.status = Self.status(for: error) }
            throw error
        }
    }

    public func rename(_ id: UUID, alias: String) throws {
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        update(id) { $0.record.alias = trimmed.isEmpty ? nil : String(trimmed.prefix(60)) }
        try save()
    }

    /// 解绑本应用中的账号。删除本地历史，登出并删除自有目录，不影响其他客户端，也不撤销官网上的授权。
    public func remove(_ id: UUID) async throws {
        guard let state = state(id), state.status != .signingIn else { return }
        // 先移除，刷新中的旧请求返回后找不到该账号，结果自然丢弃。
        states.removeAll { $0.id == id }
        generations[id] = nil
        publish()
        try? database?.delete(account: id)
        // 索引写入失败也要完成清理，再把错误交给界面。
        let saved = Result { try save() }
        let refresh = refreshes[id]
        refresh?.cancel()
        await refresh?.value
        await discard(state.record)
        try saved.get()
    }

    // MARK: 刷新

    /// 手动刷新。忽略本地缓存时间，但服务限流期间不发送请求。
    public func refresh(_ id: UUID) async {
        if let running = refreshes[id] { return await running.value }
        guard let state = state(id), state.status != .signingIn, let provider = providers[state.record.service] else { return }
        if let until = RefreshPolicy.blockedUntil(state), until > now() { return }
        update(id) { $0.status = .refreshing }
        let generation = generations[id, default: 0]
        let home = home(for: id, service: state.record.service)
        let task = Task {
            await acquire()
            let result: Result<AccountReading, any Error>
            do {
                try Task.checkCancellation()
                result = .success(try await provider.refresh(home: home))
            } catch { result = .failure(translated(error, provider)) }
            release()
            finishRefresh(id, generation: generation, result)
        }
        refreshes[id] = task
        await task.value
    }

    public func refreshAll() async { await refresh(states.map(\.id)) }

    /// 刷新已到期的账号，返回下次需要检查的时间。正在刷新的账号一并等待，否则会漏算其下次时间。
    public func refreshDue() async -> Date? {
        let time = now()
        await refresh(states.filter { state in
            guard providers[state.record.service] != nil else { return false }
            return state.status == .refreshing || RefreshPolicy.nextCheck(for: state).map { $0 <= time } ?? false
        }.map(\.id))
        return states.filter { providers[$0.record.service] != nil }.compactMap(RefreshPolicy.nextCheck).min()
    }

    private func refresh(_ ids: [UUID]) async {
        await withTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { await self.refresh(id) } }
        }
    }

    private func finishRefresh(_ id: UUID, generation: Int, _ result: Result<AccountReading, any Error>) {
        refreshes[id] = nil
        guard let state = state(id), let expected = state.record.identity, generations[id, default: 0] == generation else { return }
        switch result {
        case let .success(reading) where identity(of: reading, service: state.record.service).digest == expected.digest:
            accept(reading, for: id)
        case .success:
            update(id) { $0.status = .identityMismatch; $0.lastAttempt = now() }
        case let .failure(error):
            update(id) {
                $0.status = Self.status(for: error)
                $0.lastAttempt = now()
                $0.consecutiveFailures += 1
            }
        }
    }

    private func accept(_ reading: AccountReading, for id: UUID) {
        guard let state = state(id), let digest = state.record.identity?.digest else { return }
        let isNewer = state.snapshot.map { $0.sampledAt <= reading.snapshot.sampledAt } ?? true
        if isNewer, let database {
            do {
                try database.save(reading.snapshot, account: id, digest: digest)
                historyUnavailable = false
            } catch { historyUnavailable = true }
        }
        update(id) {
            if isNewer { $0.snapshot = reading.snapshot }
            $0.status = .ready
            $0.lastAttempt = now()
            $0.consecutiveFailures = 0
        }
    }

    private func acquire() async {
        if running < Self.maximumConcurrency { running += 1; return }
        await withCheckedContinuation { queue.append($0) }
    }

    /// 有等待者时直接移交名额，避免新请求插队后超出上限。
    private func release() {
        if queue.isEmpty { running -= 1 } else { queue.removeFirst().resume() }
    }

    // MARK: 历史

    public func history(_ id: UUID) -> [QuotaSample] { (try? database?.history(account: id)) ?? [] }

    public func clearHistory(_ id: UUID) throws { try database?.clearHistory(account: id) }

    // MARK: 内部

    private func beginLogin() throws {
        guard !loginInProgress else { throw AccountFailure.loginInProgress }
        loginInProgress = true
    }

    private func translated(_ error: any Error, _ provider: any AccountProvider) -> any Error {
        if error is CancellationError { return error }
        // 索引写入失败不属于服务问题，原样交给界面。
        if (error as NSError).domain == NSCocoaErrorDomain { return error }
        return provider.failure(for: error)
    }

    /// 取消不代表登录失效，恢复为待刷新。
    private static func status(for error: any Error) -> AccountStatus {
        error is CancellationError ? .idle : AccountStatus((error as? AccountFailure) ?? .unreadable)
    }

    private func discard(_ record: AccountRecord) async {
        let home = home(for: record.id, service: record.service)
        guard let provider = providers[record.service], FileManager.default.fileExists(atPath: home.path) else { return }
        // 在独立任务中登出，用户取消登录时也要完成清理。
        let signedOut = await Task { (try? await provider.signOut(home: home)) != nil }.value
        // 登出失败时保留目录。删掉它会让钥匙串条目失去对应的登出途径。
        guard signedOut else { return }
        try? FileManager.default.removeItem(at: home.deletingLastPathComponent())
    }

    private func identity(of reading: AccountReading, service: AccountService) -> AccountIdentity {
        AccountIdentity(service: service, userID: reading.userID, workspaceID: reading.workspaceID,
                        email: reading.email, salt: salt)
    }

    private func state(_ id: UUID) -> AccountState? { states.first { $0.id == id } }

    private func update(_ id: UUID, _ change: (inout AccountState) -> Void) {
        guard let index = states.firstIndex(where: { $0.id == id }) else { return }
        change(&states[index])
        publish()
    }

    private func save() throws {
        // 登录尚未完成的账号没有身份，不写入索引。
        try file.save(Index(salt: salt, records: states.map(\.record).filter { $0.identity != nil }))
    }

    private func publish() { observers.values.forEach { $0.yield(states) } }
    private func removeObserver(_ id: UUID) { observers[id] = nil }
}
