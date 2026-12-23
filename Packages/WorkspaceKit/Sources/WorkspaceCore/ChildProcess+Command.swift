import Foundation

public struct DeadlineExceeded: Error { public init() {} }

public extension ChildProcess {
    /// 到期或取消时结束进程，使读取随输出关闭而返回。任何情况下都会回收整个进程组。
    func withDeadline<Result: Sendable>(_ limit: Duration, _ body: @Sendable () async throws -> Result) async throws -> Result {
        let timer = Task {
            try await Task.sleep(for: limit)
            await shutdown(grace: .zero)
        }
        let result: Swift.Result<Result, any Error>
        do {
            result = .success(try await withTaskCancellationHandler { try await body() } onCancel: {
                Task { await self.shutdown(grace: .zero) }
            })
        } catch { result = .failure(error) }
        // 计时任务已走完说明是超时结束的进程，此时的输出不可信。
        timer.cancel()
        let expired = (try? await timer.value) != nil
        await shutdown(grace: .milliseconds(500))
        try Task.checkCancellation()
        if expired { throw DeadlineExceeded() }
        return try result.get()
    }

    /// 读取全部输出直到退出。`onLine` 在每行到达时调用。
    func collect(within limit: Duration, onLine: @escaping @Sendable (Data) async throws -> Void = { _ in }) async throws
        -> (status: Int32, output: Data) {
        try await withDeadline(limit) {
            var output = Data()
            for await line in self.lines {
                output += line + [0x0A]
                try await onLine(line)
            }
            try Task.checkCancellation()
            return (await self.waitForExit(), output)
        }
    }
}
