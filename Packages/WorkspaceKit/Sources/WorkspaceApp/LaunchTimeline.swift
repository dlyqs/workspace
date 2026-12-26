import Darwin
import Foundation
import OSLog
import WorkbenchKit

/// 启动耗时，从系统创建进程算起。只记录阶段名和毫秒数。
/// 查看：log show --last 5m --predicate 'subsystem == "app.workspace.Workspace"'
@MainActor
enum LaunchTimeline {
    private static let log = Logger(subsystem: "app.workspace.Workspace", category: "launch")
    private static let signposter = OSSignposter(subsystem: "app.workspace.Workspace", category: "launch")

    static func mark(_ stage: String) {
        signposter.emitEvent("launch", "\(stage, privacy: .public)")
        log.notice("\(stage, privacy: .public)：\(milliseconds, format: .fixed(precision: 0), privacy: .public) ms")
    }

    /// 只观察已经挂载的本地终端。恢复项目布局时不额外启动 shell 或 SSH。
    static func visibleTerminal(in workbench: WorkbenchController) -> TerminalPanel? {
        for descriptor in workbench.layout.panels {
            let content = workbench.content(descriptor.id)
            if let terminal = (content as? TerminalPanel) ?? (content as? ProjectPanel)?.terminal,
               terminal.session.isRunning, terminal.view.window != nil, !terminal.view.isHiddenOrHasHiddenAncestor {
                return terminal
            }
        }
        return nil
    }

    static func markFirstTerminal(in workbench: WorkbenchController) {
        visibleTerminal(in: workbench)?.session.onNextOutput { mark("终端可输入") }
    }

    private static var milliseconds: Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return .nan }
        let start = info.kp_proc.p_starttime
        return (Date().timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1e6) * 1000
    }
}
