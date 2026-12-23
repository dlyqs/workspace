import Darwin
import Foundation

/// 需要用户处理的提示。返回 nil 表示取消。
public enum SSHQuestion: Equatable, Sendable {
    case verifyHost(HostKeyPrompt)
    case password(SSHTarget)
    case keyPassphrase(path: String)
    case other(String)
}

public typealias SSHQuestionHandler = @Sendable (SSHQuestion) async -> String?

/// 为一次 SSH 连接应答提示。每个连接有独立的套接字、令牌和进程归属。
///
/// 自动填充密码需同时满足：令牌正确、对端是应用自带的应答程序、它由本次 ssh 直接启动、
/// 提示与目标完全一致、且本次连接尚未填充过。ssh 只在主机密钥通过后才询问密码。
public final class AskPassBroker: @unchecked Sendable {
    private let target: SSHTarget
    private let helper: String
    private let savedPassword: @Sendable () -> String?
    private let ask: SSHQuestionHandler
    private let token: String
    private let directory: String
    private let listener: Int32
    private let source: any DispatchSourceRead
    private let queue = DispatchQueue(label: "app.workspace.askpass", attributes: .concurrent)

    private let state = NSCondition()
    private var sshPID: pid_t?
    private var usedPassword = false
    private var isCancelled = false
    private var isClosed = false

    public enum Failure: Error, Equatable { case socket(errno: Int32), helperMissing }

    public init(
        target: SSHTarget, helper: URL, savedPassword: @escaping @Sendable () -> String?, ask: @escaping SSHQuestionHandler
    ) throws {
        guard let resolved = Self.realPath(helper.path), access(resolved, X_OK) == 0 else { throw Failure.helperMissing }
        self.target = target
        self.helper = resolved
        self.savedPassword = savedPassword
        self.ask = ask
        token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()

        var template = Array((NSTemporaryDirectory() + "ws-XXXXXX").utf8CString)
        // mkdtemp 创建的目录只有当前用户可进入。
        guard mkdtemp(&template) != nil else { throw Failure.socket(errno: errno) }
        directory = String(decoding: template.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        listener = descriptor
        let path = directory + "/s"
        guard descriptor >= 0,
              AskPassWire.withAddress(path, { bind(descriptor, $0, $1) }) == 0,
              chmod(path, 0o600) == 0, listen(descriptor, 4) == 0 else {
            let code = errno
            if descriptor >= 0 { Darwin.close(descriptor) }
            unlink(path)
            rmdir(directory)
            throw Failure.socket(errno: code)
        }
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        _ = fcntl(listener, F_SETFL, O_NONBLOCK)
        source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptConnection() }
        source.setCancelHandler { [listener, directory] in
            Darwin.close(listener)
            unlink(directory + "/s")
            rmdir(directory)
        }
        source.activate()
    }

    deinit { source.cancel() }

    /// 只传给本次 ssh 子进程的变量。不含密码。
    public var environment: [String: String] {
        ["SSH_ASKPASS": helper, "SSH_ASKPASS_REQUIRE": "force",
         AskPassWire.socketVariable: directory + "/s", AskPassWire.tokenVariable: token]
    }

    /// ssh 启动后登记其进程号。登记前到达的请求会等待。
    public func attach(pid: pid_t) {
        state.withLock { sshPID = pid; state.broadcast() }
    }

    public func close() {
        state.withLock { isClosed = true; state.broadcast() }
        source.cancel()
    }

    private func acceptConnection() {
        let connection = accept(listener, nil, nil)
        guard connection >= 0 else { return }
        _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
        // 监听端的非阻塞属性会被继承，应答使用阻塞读写和超时。
        _ = fcntl(connection, F_SETFL, 0)
        _ = fcntl(connection, F_SETNOSIGPIPE, 1)
        var limit = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        queue.async { [weak self] in
            guard let self, let peer = verifiedPeer(connection), let data = AskPassWire.readAll(connection),
                  let request = try? JSONDecoder().decode(AskPassWire.Request.self, from: data),
                  request.token == token, let origin = origin(of: peer) else {
                Darwin.close(connection)
                return
            }
            Task {
                let answer = await self.answer(request.prompt, isDirect: origin == .direct)
                if let reply = try? JSONEncoder().encode(AskPassWire.Reply(answer: answer)) {
                    AskPassWire.writeAll(connection, reply)
                }
                Darwin.close(connection)
            }
        }
    }

    func answer(_ prompt: String, isDirect: Bool) async -> String? {
        // 跳板机由 ssh 再启动一个 ssh，其提示不属于目标主机，一律交给用户。
        let kind = isDirect ? AskPassPrompt.classify(prompt, target: target)
            : AskPassPrompt.classify(prompt, target: SSHTarget(user: "", host: "", port: 0))
        switch kind {
        case let .hostKey(details):
            // 回复指纹本身而不是 yes，ssh 会再次核对两者一致。
            return await question(.verifyHost(details)) == nil ? "no" : details.fingerprint
        case .password:
            let first = state.withLock { () -> Bool in
                defer { usedPassword = true }
                return !usedPassword && !isClosed
            }
            guard first else { return nil }
            if let password = savedPassword() { return password }
            return await question(.password(target))
        case let .keyPassphrase(path):
            return await question(.keyPassphrase(path: path))
        case let .other(text):
            return await question(.other(text))
        }
    }

    /// 用户取消后，ssh 会换一种认证方式继续询问。取消应结束本次连接的全部询问。
    private func question(_ question: SSHQuestion) async -> String? {
        guard !state.withLock({ isCancelled || isClosed }) else { return nil }
        let answer = await ask(question)
        if answer == nil { state.withLock { isCancelled = true } }
        return answer
    }

    private enum Origin { case direct, descendant }

    private func verifiedPeer(_ connection: Int32) -> pid_t? {
        var uid = uid_t(), gid = gid_t()
        guard getpeereid(connection, &uid, &gid) == 0, uid == getuid() else { return nil }
        var pid = pid_t(), size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(connection, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0,
              let path = Self.realPath(String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)),
              path == helper else { return nil }
        return pid
    }

    private func origin(of peer: pid_t) -> Origin? {
        let expected: pid_t? = state.withLock {
            let deadline = Date(timeIntervalSinceNow: 5)
            while sshPID == nil, !isClosed, state.wait(until: deadline) {}
            return isClosed ? nil : sshPID
        }
        guard let expected, var current = Self.parent(of: peer) else { return nil }
        if current == expected { return .direct }
        for _ in 0..<8 {
            guard let next = Self.parent(of: current), next > 1 else { return nil }
            if next == expected { return .descendant }
            current = next
        }
        return nil
    }

    private static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    private static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}
