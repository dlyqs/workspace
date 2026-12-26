import AppKit
import Darwin
import SwiftTerm

public enum TerminalState: Equatable, Sendable {
    case idle
    case running(pid: pid_t)
    /// 被信号结束时没有退出码。
    case exited(code: Int32?)
}

/// 一个终端视图及其 PTY。视图可在窗口间移动，进程随会话而非视图层级存在。
@MainActor
public final class TerminalSession {
    public let view: LocalProcessTerminalView
    public private(set) var state: TerminalState = .idle { didSet { onStateChange?(state) } }
    public private(set) var title = ""

    public var onStateChange: ((TerminalState) -> Void)?
    public var onTitleChange: ((String) -> Void)?

    static let maximumScrollbackLines = 10_000
    static let maximumScrollbackBytes = 32 << 20

    private let guardian: TerminalGuardian
    private var device: dev_t?
    private var scrollback = 0
    private var outputRequest = 0

    public init(font: NSFont = .monospacedSystemFont(ofSize: 13, weight: .regular)) {
        var options = TerminalOptions.default
        options.scrollback = Self.scrollbackLines(columns: 80)
        options.kittyClipboardPolicy = []
        // 终端内图片按屏幕计费，默认上限过大。
        options.kittyGraphics.storageLimitBytesPerScreen = 32 << 20
        scrollback = options.scrollback
        view = WorkspaceTerminalView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 400), font: font, options: options)
        view.minimumContrastRatio = 4.5
        view.caretViewTracksFocus = true
        view.selectedTextBackgroundColor = .selectedTextBackgroundColor
        view.selectedTextForegroundColor = .selectedTextColor
        guardian = TerminalGuardian(view: view)
        view.terminalDelegate = guardian
        view.processDelegate = guardian
        guardian.session = self
    }

    public var isRunning: Bool { if case .running = state { true } else { false } }

    /// 启动程序。上一个进程结束后可在同一视图内再次启动，保留已有输出。
    @discardableResult
    public func launch(_ spec: LaunchSpec) -> Bool {
        guard !isRunning else { return false }
        view.startProcess(
            executable: spec.executable, args: spec.arguments,
            environment: spec.environment.map { "\($0.key)=\($0.value)" },
            execName: spec.argumentZero, currentDirectory: spec.directory)
        let pid = view.process.shellPid
        guard pid > 0 else {
            state = .exited(code: nil)
            return false
        }
        device = withDescriptor { descriptor in
            var info = stat()
            guard let name = ptsname(descriptor), stat(name, &info) == 0 else { return nil }
            return info.st_rdev
        }
        state = .running(pid: pid)
        return true
    }

    public func send(_ text: String) { view.process.send(data: ArraySlice(Array(text.utf8))) }

    /// 下一次收到程序输出时在主线程调用一次。
    public func onNextOutput(_ body: @escaping @MainActor () -> Void) {
        outputRequest &+= 1
        let request = outputRequest
        view.setProcessOutputHandler { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.outputRequest == request else { return }
                self.outputRequest &+= 1
                self.view.setProcessOutputHandler(nil)
                body()
            }
        }
    }

    /// 前台正在运行的程序名。停在 shell 提示符时为 nil。
    public var foregroundProgram: String? {
        guard case let .running(pid) = state else { return nil }
        guard let group = withDescriptor({ tcgetpgrp($0) }), group > 0, group != pid else { return nil }
        return TerminalProcesses.name(of: group) ?? "程序"
    }

    public var workingDirectory: String? {
        guard case let .running(pid) = state else { return nil }
        return TerminalProcesses.workingDirectory(of: pid)
    }

    /// 当前屏幕与回滚的文字，供测试核对。
    public var text: String { String(decoding: view.getBufferAsData(), as: UTF8.self) }

    /// 结束会话。先发 HUP 让 shell 正常收尾，仍存活的进程再强制结束。
    public func close() async {
        guard case let .running(pid) = state else { return }
        let device = device
        func members() -> [pid_t] {
            device.map { TerminalProcesses.attached(to: $0, session: pid) } ?? []
        }
        func signal(_ signal: Int32, to members: [pid_t]) {
            for member in members where getsid(member) == pid { kill(member, signal) }
            // 启动后可能还没建立控制终端。退出回调也可能已在同一视图启动了新会话。
            if !members.contains(pid), view.process.shellPid == pid { kill(pid, signal) }
        }
        signal(SIGHUP, to: members())
        for step in 0..<100 {
            let remaining = members()
            if state != .running(pid: pid), remaining.isEmpty { return }
            if step == 50 { signal(SIGKILL, to: remaining) }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    fileprivate func terminated(_ code: Int32?) { state = .exited(code: code) }

    fileprivate func titleChanged(_ value: String) {
        // 标题由终端内程序控制，去掉控制字符并限制长度。
        title = String(value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(120).map(Character.init))
        onTitleChange?(title)
    }

    fileprivate func columnsChanged(_ columns: Int) {
        let lines = Self.scrollbackLines(columns: columns)
        guard lines != scrollback else { return }
        scrollback = lines
        // 当前仍在尺寸回调内，下一轮再调整缓冲区。
        DispatchQueue.main.async { [weak self] in self?.view.changeScrollback(lines) }
    }

    /// 行数上限按列宽折算，使极宽窗口的回滚也不超过字节上限。单元格按 16 字节估算。
    static func scrollbackLines(columns: Int) -> Int {
        min(maximumScrollbackLines, maximumScrollbackBytes / (max(columns, 1) * 16))
    }

    private func withDescriptor<Result>(_ body: (Int32) -> Result?) -> Result? {
        guard case let .success(descriptor?) = view.process.duplicatePrimaryDescriptor() else { return nil }
        defer { Darwin.close(descriptor) }
        return body(descriptor)
    }
}

/// 拦截终端控制序列的外部副作用。
/// SwiftTerm 的本地终端视图默认允许 OSC 52 读写剪贴板，这里拒绝，用户主动复制粘贴不受影响。
@MainActor
final class TerminalGuardian: TerminalViewDelegate, LocalProcessTerminalViewDelegate {
    private unowned let view: LocalProcessTerminalView
    weak var session: TerminalSession?

    init(view: LocalProcessTerminalView) { self.view = view }

    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func kittyClipboardCapabilities(source: TerminalView) -> KittyClipboardCapabilities { [] }
    func kittyClipboardAvailableMimeTypes(source: TerminalView, location: KittyClipboardLocation) -> [String]? { nil }
    func kittyClipboardRead(
        source: TerminalView, location: KittyClipboardLocation, mimeType: String
    ) -> KittyClipboardReadResult? { nil }
    func kittyClipboardWrite(
        source: TerminalView, location: KittyClipboardLocation, content: KittyClipboardWriteContent
    ) -> KittyClipboardWriteResult { .unsupported }
    func kittyClipboardRequestPermission(
        source: TerminalView, request: KittyClipboardPermissionRequest
    ) -> KittyClipboardPermissionResult { .deny }

    /// 链接文字可能与目标不同，打开前始终展示完整地址。
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        guard let url = Self.openableURL(request.link), let window = source.window else { return }
        let alert = NSAlert()
        alert.messageText = "打开终端中的链接？"
        alert.informativeText = url.absoluteString
        alert.addButton(withTitle: "打开")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { NSWorkspace.shared.open(url) } }
    }

    static func openableURL(_ link: String) -> URL? {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host()?.isEmpty == false else { return nil }
        return url
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        view.sizeChanged(source: source, newCols: newCols, newRows: newRows)
        session?.columnsChanged(newCols)
    }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { view.send(source: source, data: data) }
    func setTerminalTitle(source: TerminalView, title: String) { session?.titleChanged(title) }
    func scrolled(source: TerminalView, position: Double) {
        (source as? WorkspaceTerminalView)?.updateScrollIndicator(position: position)
    }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func progressReport(source: TerminalView, report: Terminal.ProgressReport) {}
    func notification(source: TerminalView, title: String, body: String) {}
    // 两个协议都带默认实现，需要明确指定。
    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {}
    func selectionFinished(source: TerminalView) {}

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) { session?.terminated(exitCode) }
    func processFailedToStart(source: TerminalView, error: LocalProcessError) { session?.terminated(nil) }
}
