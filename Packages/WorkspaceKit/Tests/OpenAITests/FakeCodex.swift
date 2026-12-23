import Foundation
@testable import ProviderOpenAI
import WorkspaceCore

/// 按目录返回合成响应的假服务。同一目录的登录状态跨会话保留，模拟重启。
final class FakeCodex: @unchecked Sendable {
    struct Profile { var userID: String; var email: String; var limits: String; var delay: Duration = .zero }

    private let lock = NSLock()
    private var signedIn: [String: Profile] = [:]
    private var nextLogin: Profile?
    private(set) var log: [(home: String, method: String)] = []
    private(set) var active = 0
    private(set) var peak = 0
    var reportedHome: String?
    var loginURL = "https://auth.openai.com/oauth/authorize"
    var completesLogin = true

    func prepareLogin(_ profile: Profile?) { lock.withLock { nextLogin = profile } }
    func replaceAccount(home: URL, with profile: Profile?) { lock.withLock { signedIn[home.path] = profile } }
    func methods(home: URL) -> [String] { lock.withLock { log.filter { $0.home == home.path }.map(\.method) } }

    var client: CodexAccountClient {
        CodexAccountClient(launch: { Session(owner: self, home: $0) }, loginTimeout: .milliseconds(300),
                           requestTimeout: .milliseconds(500))
    }

    final class Session: LineTransport, @unchecked Sendable {
        let lines: AsyncStream<Data>
        private let output: AsyncStream<Data>.Continuation
        private let owner: FakeCodex
        private let home: URL

        init(owner: FakeCodex, home: URL) {
            (lines, output) = AsyncStream.makeStream()
            self.owner = owner
            self.home = home
            owner.lock.withLock { owner.active += 1; owner.peak = max(owner.peak, owner.active) }
        }

        func close() async {
            owner.lock.withLock { owner.active -= 1 }
            output.finish()
        }

        func send(_ line: Data) throws {
            let message = try JSONSerialization.jsonObject(with: line) as! [String: Any]
            guard let method = message["method"] as? String else { return }
            owner.lock.withLock { owner.log.append((home.path, method)) }
            guard let id = message["id"] as? Int else { return }
            let profile = owner.lock.withLock { owner.signedIn[home.path] }
            switch method {
            case "initialize":
                reply(id, #"{"codexHome":"\#(owner.reportedHome ?? home.path)"}"#)
            case "account/login/start":
                let login = "login-\(id)"
                reply(id, #"{"type":"chatgpt","loginId":"\#(login)","authUrl":"\#(owner.loginURL)"}"#)
                guard owner.completesLogin else { return }
                let next = owner.lock.withLock { owner.nextLogin }
                if let next { owner.lock.withLock { owner.signedIn[home.path] = next } }
                emit(#"{"method":"account/login/completed","params":{"loginId":"\#(login)","success":\#(next != nil),"error":null}}"#)
            case "account/read":
                guard let profile else { return reply(id, #"{"account":null,"requiresOpenaiAuth":true}"#) }
                reply(id, #"{"account":{"type":"chatgpt","email":"\#(profile.email)","planType":"plus"},"userId":"\#(profile.userID)","requiresOpenaiAuth":true}"#)
            case "account/rateLimits/read":
                guard let profile else {
                    return emit(#"{"id":\#(id),"error":{"code":-32600,"message":"codex account authentication required to read rate limits"}}"#)
                }
                Task {
                    try? await Task.sleep(for: profile.delay)
                    self.reply(id, profile.limits)
                }
            case "account/logout":
                owner.lock.withLock { owner.signedIn[home.path] = nil }
                reply(id, "{}")
            default:
                reply(id, "{}")
            }
        }

        private func reply(_ id: Int, _ result: String) { emit(#"{"id":\#(id),"result":\#(result)}"#) }
        private func emit(_ text: String) { output.yield(Data(text.utf8)) }
    }

    static func limits(_ used: Int) -> String {
        """
        {"rateLimits":{"limitId":"codex","planType":"plus","primary":{"usedPercent":\(used),"windowDurationMins":300,"resetsAt":1798000000}}}
        """
    }
}

func temporaryPaths() -> AppPaths {
    AppPaths(root: FileManager.default.temporaryDirectory
        .appendingPathComponent("workspace-tests-\(UUID().uuidString)", isDirectory: true))
}
