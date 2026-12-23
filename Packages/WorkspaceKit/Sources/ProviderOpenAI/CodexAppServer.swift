import Foundation
import WorkspaceCore

public enum CodexError: Error, Equatable {
    case clientNotFound
    case isolationViolated
    case plaintextCredential
    case notSignedIn
    case unsupportedAccount(String)
    case loginFailed
    case loginTimedOut
    case untrustedLoginURL
    case missingIdentity
    case server(code: Int, message: String)
    case timedOut(String)
    case disconnected
    case malformedResponse(String)
}

/// 行分隔 JSON 传输。测试用合成实现替换真实进程。
public protocol LineTransport: Sendable {
    var lines: AsyncStream<Data> { get }
    func send(_ line: Data) throws
    func close() async
}

struct ProcessTransport: LineTransport {
    let process: ChildProcess
    var lines: AsyncStream<Data> { process.lines }
    func send(_ line: Data) throws { try process.write(line + [0x0A]) }
    func close() async { await process.shutdown() }
}

/// 一次短生命周期的 `codex app-server` 会话。只发送账号相关请求，不启动模型会话。
actor CodexAppServer {
    private let transport: any LineTransport
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Data, any Error>] = [:]
    private var completedLogins: [String: CodexWire.LoginCompleted] = [:]
    private var loginWaiters: [String: CheckedContinuation<CodexWire.LoginCompleted, any Error>] = [:]
    private var reader: Task<Void, Never>?
    private var isClosed = false

    init(transport: any LineTransport) { self.transport = transport }

    /// 初始化并核对服务端实际使用的配置目录，防止误用默认账号。
    func start(expectedHome: URL) async throws {
        reader = Task { [weak self, lines = transport.lines] in
            for await line in lines { await self?.receive(line) }
            await self?.disconnect()
        }
        let response: CodexWire.Initialize = try await request("initialize", [
            "clientInfo": ["name": "workspace", "title": "Workspace", "version": "0.1.0"],
        ])
        guard Self.canonical(response.codexHome) == Self.canonical(expectedHome.path) else {
            throw CodexError.isolationViolated
        }
        try send(["method": "initialized"])
    }

    func request<Response: Decodable>(
        _ method: String, _ params: [String: any Sendable]? = nil, timeout: Duration = .seconds(20)
    ) async throws -> Response {
        let id = nextID
        nextID += 1
        var message: [String: any Sendable] = ["id": id, "method": method]
        if let params { message["params"] = params }
        let timer = Task { [weak self] in
            try await Task.sleep(for: timeout)
            await self?.fail(id, CodexError.timedOut(method))
        }
        defer { timer.cancel() }
        let data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
                if let error = unavailableError {
                    continuation.resume(throwing: error)
                    return
                }
                pending[id] = continuation
                do { try send(message) } catch { fail(id, CodexError.disconnected) }
            }
        } onCancel: {
            Task { await self.fail(id, CancellationError()) }
        }
        do { return try JSONDecoder().decode(Response.self, from: data) } catch {
            // 只报告方法名。原始响应可能含账号信息。
            throw CodexError.malformedResponse(method)
        }
    }

    func waitForLogin(_ loginID: String, timeout: Duration) async throws -> CodexWire.LoginCompleted {
        if let done = completedLogins.removeValue(forKey: loginID) { return done }
        let timer = Task { [weak self] in
            try await Task.sleep(for: timeout)
            await self?.failLogin(loginID, CodexError.loginTimedOut)
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<CodexWire.LoginCompleted, any Error>) in
                if let error = unavailableError {
                    continuation.resume(throwing: error)
                    return
                }
                loginWaiters[loginID] = continuation
            }
        } onCancel: {
            Task { await self.failLogin(loginID, CancellationError()) }
        }
    }

    func close() async {
        await transport.close()
        disconnect()
        reader?.cancel()
    }

    private var unavailableError: (any Error)? {
        if isClosed { return CodexError.disconnected }
        return Task.isCancelled ? CancellationError() : nil
    }

    private func send(_ message: [String: any Sendable]) throws {
        try transport.send(JSONSerialization.data(withJSONObject: message))
    }

    private func receive(_ line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        if let method = object["method"] as? String {
            if let id = object["id"] {
                // 服务端可能要求执行命令或审批。本应用只读额度，一律拒绝。
                let reply: [String: Any] = ["id": id, "error": ["code": -32601, "message": "unsupported"]]
                if let data = try? JSONSerialization.data(withJSONObject: reply) { try? transport.send(data) }
            } else if method == "account/login/completed",
                      let params = object["params"],
                      let data = try? JSONSerialization.data(withJSONObject: params),
                      let event = try? JSONDecoder().decode(CodexWire.LoginCompleted.self, from: data),
                      let loginID = event.loginId {
                if let waiter = loginWaiters.removeValue(forKey: loginID) {
                    waiter.resume(returning: event)
                } else {
                    completedLogins[loginID] = event
                }
            }
            return
        }
        guard let id = object["id"] as? Int, let continuation = pending.removeValue(forKey: id) else { return }
        if let error = object["error"] as? [String: Any] {
            continuation.resume(throwing: CodexError.server(
                code: error["code"] as? Int ?? 0, message: error["message"] as? String ?? ""))
        } else {
            let result = object["result"] ?? [String: Any]()
            let data = try? JSONSerialization.data(withJSONObject: result, options: .fragmentsAllowed)
            continuation.resume(returning: data ?? Data())
        }
    }

    private func fail(_ id: Int, _ error: any Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func failLogin(_ id: String, _ error: any Error) {
        loginWaiters.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func disconnect() {
        isClosed = true
        let requests = pending.values, logins = loginWaiters.values
        pending = [:]
        loginWaiters = [:]
        requests.forEach { $0.resume(throwing: CodexError.disconnected) }
        logins.forEach { $0.resume(throwing: CodexError.disconnected) }
    }

    private static func canonical(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }
}
