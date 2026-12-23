import Darwin
import Foundation

/// 应答程序与应用之间的本地协议。请求和回复各为一段 JSON，以关闭写端表示结束。
public enum AskPassWire {
    public static let socketVariable = "WORKSPACE_ASKPASS_SOCKET"
    public static let tokenVariable = "WORKSPACE_ASKPASS_TOKEN"

    struct Request: Codable { var token: String; var prompt: String }
    struct Reply: Codable { var answer: String? }

    static let maximumBytes = 64 << 10

    static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    static func withAddress<Result>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result) -> Result? {
        guard var address = address(path) else { return nil }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func readAll(_ descriptor: Int32) -> Data? {
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            if count < 0 { return nil }
            if count == 0 { return data }
            data.append(contentsOf: buffer[0..<count])
            if data.count > maximumBytes { return nil }
        }
    }

    @discardableResult
    static func writeAll(_ descriptor: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = write(descriptor, raw.baseAddress! + offset, raw.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }
}

/// SSHAskPass 程序的全部逻辑。答案只写到 ssh 读取的标准输出，不落日志。
public enum AskPassHelper {
    public static func run(arguments: [String], environment: [String: String]) -> Int32 {
        guard let path = environment[AskPassWire.socketVariable], let token = environment[AskPassWire.tokenVariable],
              arguments.count > 1 else { return 1 }
        signal(SIGPIPE, SIG_IGN)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return 1 }
        defer { close(descriptor) }
        guard AskPassWire.withAddress(path, { connect(descriptor, $0, $1) }) == 0,
              let request = try? JSONEncoder().encode(AskPassWire.Request(token: token, prompt: arguments[1])),
              AskPassWire.writeAll(descriptor, request) else { return 1 }
        shutdown(descriptor, SHUT_WR)
        guard let data = AskPassWire.readAll(descriptor),
              let reply = try? JSONDecoder().decode(AskPassWire.Reply.self, from: data),
              let answer = reply.answer else { return 1 }
        return AskPassWire.writeAll(STDOUT_FILENO, Data((answer + "\n").utf8)) ? 0 : 1
    }
}
