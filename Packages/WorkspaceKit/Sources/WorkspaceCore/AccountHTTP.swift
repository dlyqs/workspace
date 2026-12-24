import Foundation

/// 携带登录凭据的只读请求。不缓存、不保存 Cookie，也不跟随重定向，避免凭据被带到其他地址。
public struct AccountHTTP: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    private let transport: Transport

    public init(transport: @escaping Transport) { self.transport = transport }

    public static let system: AccountHTTP = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 40
        let session = URLSession(configuration: configuration, delegate: RedirectBlocker(), delegateQueue: nil)
        return AccountHTTP { request in
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }()

    /// 返回成功响应的正文。`headers` 含凭据，不得记录。
    public func json(_ url: URL, headers: [String: String], body: Data? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Workspace/0.1", forHTTPHeaderField: "User-Agent")
        return try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let data: Data, status: Int
        do { (data, status) = try await transport(request) } catch let error as URLError {
            throw error.code == .cancelled ? CancellationError() : AccountFailure.network
        }
        switch status {
        case 200..<300: return data
        // 凭据由官方应用续期，本应用只能等待。
        case 401: throw AccountFailure.waitingForClient
        case 403: throw AccountFailure.accessDenied
        case 429: throw AccountFailure.rateLimited
        case 500...: throw AccountFailure.network
        default: throw AccountFailure.unreadable
        }
    }
}

private final class RedirectBlocker: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

/// 只取出令牌中的声明用于识别账号，不验证签名，不能作为信任依据。
public enum TokenClaims {
    public static func decode(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        return Data(base64Encoded: payload).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}
