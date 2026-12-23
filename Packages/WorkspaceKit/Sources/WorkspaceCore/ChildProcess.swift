import Darwin
import Foundation

public enum ChildProcessError: Error, Equatable {
    case spawnFailed(errno: Int32)
    case closed
}

/// 独立进程组的子进程。只继承标准输入输出，关闭时回收整个进程组。
/// 官方 CLI 常由 node 包装脚本再启动原生程序，只结束直接子进程会留下孤儿。
public final class ChildProcess: @unchecked Sendable {
    public let pid: pid_t
    private let lock = NSLock()
    private var stdinFD: Int32
    private var exitStatus: Int32?
    private var waiters: [CheckedContinuation<Int32, Never>] = []

    /// 与 `lock` 分开，写入大量输入时仍能排空错误输出。
    private let errorLock = NSLock()
    private var errorBytes = Data()
    private var errorClosed = true

    /// 标准输出按行切分，忽略空行。单行超过上限时结束流，避免异常输出占满内存。
    /// 指定 `rawOutputLimit` 时改为原样分块，累计达到上限后关闭管道。
    public let lines: AsyncStream<Data>

    public init(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        currentDirectory: URL,
        mergesErrorOutput: Bool = false,
        capturesErrorOutput: Bool = false,
        maximumLineBytes: Int = 4 << 20,
        rawOutputLimit: Int? = nil
    ) throws {
        var input: [Int32] = [-1, -1], output: [Int32] = [-1, -1]
        guard pipe(&input) == 0 else { throw ChildProcessError.spawnFailed(errno: errno) }
        guard pipe(&output) == 0 else {
            let code = errno
            close(input[0]); close(input[1])
            throw ChildProcessError.spawnFailed(errno: code)
        }
        var errors: [Int32] = [-1, -1]
        if capturesErrorOutput {
            guard pipe(&errors) == 0 else {
                let code = errno
                (input + output).forEach { close($0) }
                throw ChildProcessError.spawnFailed(errno: code)
            }
            _ = fcntl(errors[0], F_SETFD, FD_CLOEXEC)
        }
        // 父端描述符不得泄漏给同时创建的其他子进程，否则对端永远等不到 EOF。
        _ = fcntl(input[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(output[0], F_SETFD, FD_CLOEXEC)
        // 子进程先退出时写入应返回 EPIPE，不能让 SIGPIPE 结束整个应用。
        _ = fcntl(input[1], F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, input[0], 0)
        posix_spawn_file_actions_adddup2(&actions, output[1], 1)
        if mergesErrorOutput {
            posix_spawn_file_actions_adddup2(&actions, output[1], 2)
        } else if capturesErrorOutput {
            posix_spawn_file_actions_adddup2(&actions, errors[1], 2)
        } else {
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        }
        posix_spawn_file_actions_addchdir_np(&actions, currentDirectory.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t(), mask = sigset_t()
        sigfillset(&defaults); sigemptyset(&mask)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &mask)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(
            POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

        var argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        var envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var child: pid_t = 0
        let result = posix_spawn(&child, executable.path, &actions, &attributes, &argv, &envp)
        close(input[0]); close(output[1])
        if capturesErrorOutput { close(errors[1]) }
        guard result == 0 else {
            close(input[1]); close(output[0])
            if capturesErrorOutput { close(errors[0]) }
            throw ChildProcessError.spawnFailed(errno: result)
        }
        pid = child
        stdinFD = input[1]

        errorClosed = !capturesErrorOutput
        let readFD = output[0], errorFD = errors[0]
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        lines = stream
        if capturesErrorOutput {
            Thread.detachNewThread { [self] in
                var buffer = [UInt8](repeating: 0, count: 16384)
                while true {
                    let count = read(errorFD, &buffer, buffer.count)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { break }
                    // 只保留末尾，错误原因通常在最后。
                    errorLock.withLock { errorBytes = Data((errorBytes + buffer[0..<count]).suffix(65536)) }
                }
                close(errorFD)
                errorLock.withLock { errorClosed = true }
            }
        }
        Thread.detachNewThread {
            defer { close(readFD); continuation.finish() }
            var pending = Data()
            var buffer = [UInt8](repeating: 0, count: 65536)
            if let rawOutputLimit {
                var total = 0
                while total < rawOutputLimit {
                    let count = read(readFD, &buffer, min(buffer.count, rawOutputLimit - total))
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { return }
                    total += count
                    continuation.yield(Data(buffer[0..<count]))
                }
                return
            }
            while true {
                let count = read(readFD, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                pending.append(contentsOf: buffer[0..<count])
                while let newline = pending.firstIndex(of: 0x0A) {
                    let line = pending[pending.startIndex..<newline]
                    if !line.isEmpty { continuation.yield(Data(line)) }
                    pending = Data(pending[pending.index(after: newline)...])
                }
                if pending.count > maximumLineBytes { return }
            }
            if !pending.isEmpty { continuation.yield(pending) }
        }
        Thread.detachNewThread { [self, pid] in
            // 先观察退出而不回收，此时进程组编号仍被占用，不会误杀复用该编号的其他进程。
            var info = siginfo_t()
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
            killpg(pid, SIGKILL)
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1, errno == EINTR {}
            let signal = status & 0x7f
            let code = signal == 0 ? (status >> 8) & 0xff : 128 + signal
            lock.lock()
            exitStatus = code
            let pending = waiters
            waiters = []
            lock.unlock()
            pending.forEach { $0.resume(returning: code) }
            // 已脱离进程组的守护程序可能仍持有管道，不能让读取方一直等待。
            if rawOutputLimit != nil {
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) { continuation.finish() }
            }
        }
    }

    public var isRunning: Bool { lock.withLock { exitStatus == nil } }

    public func write(_ data: Data) throws {
        try lock.withLock {
            guard stdinFD >= 0 else { throw ChildProcessError.closed }
            try data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let count = Darwin.write(stdinFD, raw.baseAddress! + offset, raw.count - offset)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { throw ChildProcessError.closed }
                    offset += count
                }
            }
        }
    }

    public func closeInput() {
        lock.withLock {
            if stdinFD >= 0 { close(stdinFD); stdinFD = -1 }
        }
    }

    /// 退出后的错误输出。最多再等 0.5 秒，原因同上。
    public func errorOutput() async -> Data {
        _ = await waitForExit()
        for _ in 0..<50 where !errorLock.withLock({ errorClosed }) {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { continuation.resume() }
            }
        }
        return errorLock.withLock { errorBytes }
    }

    public func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            let status: Int32? = lock.withLock {
                if exitStatus == nil { waiters.append(continuation) }
                return exitStatus
            }
            if let status { continuation.resume(returning: status) }
        }
    }

    /// 先关闭输入让进程自行退出，再逐级结束进程组。
    @discardableResult
    public func shutdown(grace: Duration = .seconds(2)) async -> Int32 {
        closeInput()
        if await !exits(within: grace) {
            signalGroup(SIGTERM)
            if await !exits(within: .milliseconds(500)) { signalGroup(SIGKILL) }
        }
        return await waitForExit()
    }

    private func signalGroup(_ signal: Int32) {
        lock.withLock { if exitStatus == nil { _ = killpg(pid, signal) } }
    }

    private func exits(within limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while isRunning {
            guard ContinuousClock.now < deadline else { return false }
            // 被取消的任务也必须完成回收，因此不用会立即抛出的 Task.sleep。
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { continuation.resume() }
            }
        }
        return true
    }
}
