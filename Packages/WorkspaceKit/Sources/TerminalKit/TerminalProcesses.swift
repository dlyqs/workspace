import Darwin
import Foundation

/// 查询和结束附着在某个终端设备上的进程。
enum TerminalProcesses {
    static func attached(to device: dev_t) -> [pid_t] {
        let type = UInt32(PROC_TTY_ONLY), info = UInt32(bitPattern: device)
        let bytes = proc_listpids(type, info, nil, 0)
        guard bytes > 0 else { return [] }
        // 查询间隙可能有新进程，多留一些空间。
        var pids = [pid_t](repeating: 0, count: Int(bytes) / MemoryLayout<pid_t>.size + 16)
        let used = pids.withUnsafeMutableBytes { proc_listpids(type, info, $0.baseAddress, Int32($0.count)) }
        return pids.prefix(max(0, Int(used)) / MemoryLayout<pid_t>.size).filter { $0 > 0 && $0 != getpid() }
    }

    static func signal(_ signal: Int32, device: dev_t) {
        // 逐个进程发送。登录 shell 的后台任务各有进程组，只通知前台组会遗漏。
        attached(to: device).forEach { kill($0, signal) }
    }

    static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    static func name(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 64)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}
