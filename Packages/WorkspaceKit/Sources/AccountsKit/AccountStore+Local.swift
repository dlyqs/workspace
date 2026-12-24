import CryptoKit
import Foundation
import WorkspaceCore

/// 自动发现本机客户端的登录。登录、退出和换号都只靠比较登录概况得出，确有变化才读取额度。
extension AccountStore {
    /// 本机登录是否与上次看到的不同。读取失败的客户端在登录材料更新后也算变化，便于及时恢复。
    public func syncChanged() async {
        var services: Set<AccountService> = []
        for source in sources {
            guard let known = clients.first(where: { $0.client == source.client }), !known.isReading else { continue }
            let current = source.login()
            if known.login == nil, let current, restore(source.client, current) { continue }
            let isRecovering = known.failure != nil && known.login?.revision != current?.revision
            guard known.login?.identity != current?.identity || isRecovering else { continue }
            services.insert(source.client.service)
        }
        await sync(services)
    }

    /// 读取全部本机登录。
    func syncAll() async {
        await sync(Set(sources.map(\.client.service)))
    }

    private func sync(_ services: Set<AccountService>) async {
        await withTaskGroup(of: Void.self) { group in
            for service in services { group.addTask { await self.sync(service) } }
        }
    }

    /// 读取某服务的本机登录。重复触发时合并。`consenting` 是用户刚同意授权的客户端，只有它可以弹出钥匙串提示。
    public func sync(_ service: AccountService, consenting: LocalClient? = nil) async {
        while let running = syncs[service] {
            await running.value
            if consenting == nil { return }
        }
        let task = Task { await performSync(service, consenting: consenting) }
        syncs[service] = task
        await task.value
    }

    /// 重新加入用户移除过的本机账号。
    public func restoreIgnored() async throws {
        ignored = []
        for client in clients where client.isIgnored { update(client.client) { $0.isIgnored = false } }
        try save()
        await syncAll()
    }

    /// 记下移除时仍登录着的身份。
    func ignore(_ state: AccountState) {
        guard !state.clients.isEmpty else { return }
        if let digest = state.record.identity?.digest { ignored.insert(digest) }
        for client in state.clients {
            if let login = clients.first(where: { $0.client == client })?.login { ignored.insert(key(login, client)) }
            links[client.rawValue] = nil
            update(client) { $0.account = nil; $0.isIgnored = true }
        }
    }

    // MARK: 内部

    /// 重启后首次看到的登录若与上次相同，直接恢复关联，等到期再读取。
    private func restore(_ client: LocalClient, _ login: LocalLogin) -> Bool {
        if ignored.contains(key(login, client)) {
            update(client) { $0.login = login; $0.isIgnored = true }
            return true
        }
        guard let link = links[client.rawValue], link.key == key(login, client), state(link.account) != nil else { return false }
        update(client) { $0.login = login; $0.account = link.account }
        relink()
        return true
    }

    private func performSync(_ service: AccountService, consenting: LocalClient?) async {
        defer { syncs[service] = nil }
        var groups: [(login: LocalLogin, sources: [any LocalAccountSource])] = []
        for source in sources where source.client.service == service {
            guard let login = source.login() else {
                update(source.client) { $0 = LocalClientState(client: source.client) }
                continue
            }
            if let index = groups.firstIndex(where: { $0.login.identity == login.identity }) { groups[index].sources.append(source) }
            else { groups.append((login, [source])) }
            update(source.client) { state in
                // 换号后先解除与旧账号的关联，读取结果再决定归属。
                if state.login?.identity != login.identity { state = LocalClientState(client: source.client) }
                state.login = login
            }
        }
        relink()
        for group in groups { await read(group.sources, login: group.login, consenting: consenting) }
    }

    private func read(_ sources: [any LocalAccountSource], login: LocalLogin, consenting: LocalClient?) async {
        let group = sources.map(\.client)
        guard let first = group.first else { return }
        guard !ignored.contains(key(login, first)) else {
            for client in group { update(client) { $0.isIgnored = true } }
            return
        }
        let known = clients.first { group.contains($0.client) && $0.account != nil }?.account
        if let known, let state = state(known), consenting == nil, let until = RefreshPolicy.blockedUntil(state), until > now() { return }

        for client in group { update(client) { $0.isReading = true } }
        if let known { update(known) { $0.status = .refreshing } }
        var failures: [LocalClient: AccountFailure] = [:]
        var reading: AccountReading?
        // 用户刚同意授权的客户端先读，否则可能被另一个客户端的成功结果跳过，看起来像没有反应。
        for source in sources.sorted(by: { $0.client == consenting && $1.client != consenting }) {
            await acquire()
            do { reading = try await source.read(allowsPrompt: source.client == consenting) } catch { failures[source.client] = source.failure(for: error) }
            release()
            if reading != nil { break }
        }
        for client in group { update(client) { $0.isReading = false; $0.lastAttempt = now() } }

        // 读取期间换了号，结果无法确定属于哪一份登录，交给下一次检查。
        guard sources.allSatisfy({ failures[$0.client] == .signedOut || $0.login()?.identity == login.identity }) else {
            for client in group { update(client) { $0 = LocalClientState(client: client) } }
            if let known { update(known) { $0.status = .idle } }
            return relink()
        }
        if let reading { adopt(reading, group.filter { failures[$0] != .signedOut }, login) }
        else { fail(group, failures, known: known) }
        for client in group where failures[client] == .signedOut {
            // 登录概况可能还在，清掉关联以免重启后误认为仍在登录。
            if links.removeValue(forKey: client.rawValue) != nil { try? save() }
            update(client) { $0.account = nil; $0.failure = .signedOut }
        }
        relink()
    }

    /// 归入身份相同的账号，没有就新增一个。
    private func adopt(_ reading: AccountReading, _ group: [LocalClient], _ login: LocalLogin) {
        guard let service = group.first?.service else { return }
        let identity = identity(of: reading, service: service)
        guard !ignored.contains(identity.digest) else {
            for client in group { update(client) { $0.isIgnored = true } }
            return
        }
        let id: UUID
        if let existing = states.first(where: { $0.record.identity?.digest == identity.digest }) {
            id = existing.id
            // 组织可能改名，旧记录也可能没有名称。
            update(id) { $0.record.identity = identity }
        } else {
            let record = AccountRecord(service: service, identity: identity, createdAt: now(), ownsLogin: false)
            states.append(AccountState(record: record))
            id = record.id
        }
        for client in group {
            links[client.rawValue] = Index.Link(key: key(login, client), account: id)
            update(client) { $0.account = id; $0.failure = nil; $0.consecutiveFailures = 0 }
        }
        // 写入失败只影响重启后的识别，额度照常显示。
        try? save()
        relink()
        accept(reading, for: id)
    }

    private func fail(_ group: [LocalClient], _ failures: [LocalClient: AccountFailure], known: UUID?) {
        for client in group {
            update(client) { $0.failure = failures[client]; $0.consecutiveFailures += 1 }
        }
        guard let known, let failure = group.compactMap({ failures[$0] }).first(where: { $0 != .signedOut }) ?? failures.values.first else { return }
        update(known) {
            $0.status = AccountStatus(failure)
            $0.lastAttempt = now()
            $0.consecutiveFailures += 1
        }
    }

    /// 由客户端的关联推出各账号当前登录在哪里。
    private func relink() {
        for index in states.indices {
            let current = clients.filter { $0.account == states[index].id }.map(\.client)
            guard states[index].clients != current else { continue }
            // 退出后不再是失败，单独登录过的账号改用自己的登录。
            if current.isEmpty { states[index].status = .idle; states[index].consecutiveFailures = 0 }
            states[index].clients = current
        }
        publish()
    }

    private func update(_ client: LocalClient, _ change: (inout LocalClientState) -> Void) {
        guard let index = clients.firstIndex(where: { $0.client == client }) else { return }
        change(&clients[index])
        publish()
    }

    private func key(_ login: LocalLogin, _ client: LocalClient) -> String {
        SHA256.hash(data: Data([salt, client.service.rawValue, login.identity].joined(separator: "\u{1f}").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
}
