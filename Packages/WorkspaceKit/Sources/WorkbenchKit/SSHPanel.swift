import AppKit
import SSHKit
import WorkspaceCore

@MainActor
public final class SSHPanel: PanelContent {
    public let session: SSHSession
    public let view: NSView
    public var onChange: (() -> Void)?

    private let placeholder = NSStackView()
    private let message = NSTextField(labelWithString: "")
    private let connectButton = NSButton(title: "连接", target: nil, action: nil)
    private var openAlert: NSAlert?
    private var isWaitingAfterWake = false

    public init(profile: SSHProfile, environment: SSHEnvironment) {
        session = SSHSession(profile: profile, environment: environment)
        let container = NSView()
        view = container
        let terminal = session.terminal.view
        terminal.frame = container.bounds
        terminal.autoresizingMask = [.width, .height]
        container.addSubview(terminal)

        message.alignment = .center
        message.maximumNumberOfLines = 3
        message.lineBreakMode = .byTruncatingMiddle
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        placeholder.alignment = .centerX
        message.textColor = .secondaryLabelColor
        connectButton.bezelStyle = .rounded
        placeholder.orientation = .vertical
        placeholder.spacing = 12
        placeholder.addArrangedSubview(message)
        placeholder.addArrangedSubview(connectButton)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(placeholder)
        NSLayoutConstraint.activate([
            message.widthAnchor.constraint(lessThanOrEqualTo: placeholder.widthAnchor),
            placeholder.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            placeholder.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -32),
        ])
        connectButton.target = self
        connectButton.action = #selector(connect)
        session.onStateChange = { [weak self] _ in self?.stateChanged() }
        session.ask = { [weak self] in await self?.present($0) }
        stateChanged()
    }

    public var focusView: NSView { session.terminal.view }
    public var title: String { session.profile.name }
    public var symbol: String { "server.rack" }
    public var restorableKind: PanelDescriptor.Kind { .ssh(profileID: session.profile.id) }
    public var splitKind: PanelDescriptor.Kind { restorableKind }
    public var hasEnded: Bool {
        switch session.state {
        case .ended, .failed: true
        default: false
        }
    }
    public var closeWarning: String? { session.isActive ? "“\(session.profile.name)”的 SSH 连接仍在进行" : nil }

    public var status: PanelStatus? {
        let reconnect: (String, @MainActor () -> Void) = ("重新连接", { [weak self] in self?.connect() })
        switch session.state {
        case .disconnected: return PanelStatus("未连接", action: ("连接", { [weak self] in self?.connect() }))
        case .connecting: return PanelStatus("正在连接")
        case .running: return isWaitingAfterWake ? PanelStatus("已唤醒，等待服务器响应", level: .attention) : nil
        case .ended(code: 0): return PanelStatus("已断开", action: reconnect)
        case let .ended(code):
            let reason = code.map { "（退出码 \($0)）" } ?? ""
            return PanelStatus("连接中断\(reason)，请检查终端输出", level: .problem, action: reconnect)
        case let .failed(reason): return PanelStatus(reason, level: .problem, action: ("重试", { [weak self] in self?.connect() }))
        }
    }

    @objc public func connect() {
        Task { await session.connect() }
        session.terminal.view.window?.makeFirstResponder(session.terminal.view)
    }

    public func systemDidWake() {
        guard session.state == .running else { return }
        isWaitingAfterWake = true
        onChange?()
        // 收到任何输出即说明连接仍有效。断开则由 ssh 的保活检测结束进程。
        session.terminal.onNextOutput { [weak self] in
            self?.isWaitingAfterWake = false
            self?.onChange?()
        }
    }

    public func close() async {
        dismissAlert()
        await session.close()
    }

    private func stateChanged() {
        if !session.isActive { dismissAlert(); isWaitingAfterWake = false }
        switch session.state {
        case .disconnected:
            message.stringValue = session.profile.host
            connectButton.title = "连接"
            placeholder.isHidden = false
        case let .failed(reason):
            message.stringValue = reason
            connectButton.title = "重试"
            placeholder.isHidden = false
        default: placeholder.isHidden = true
        }
        if !placeholder.isHidden {
            message.toolTip = message.stringValue
            connectButton.setAccessibilityLabel(connectButton.title + "，" + session.profile.name)
        }
        onChange?()
    }

    private func dismissAlert() {
        guard let window = openAlert?.window else { return }
        window.sheetParent?.endSheet(window, returnCode: .cancel)
    }

    private func present(_ question: SSHQuestion) async -> String? {
        guard let window = view.window else { return nil }
        let alert = NSAlert()
        var field: NSSecureTextField?
        switch question {
        case let .verifyHost(key):
            alert.alertStyle = .warning
            alert.messageText = "首次连接 \(key.host)，请核对主机指纹"
            alert.informativeText = "\(key.keyType)\n\(key.fingerprint)\n\n请与服务器控制台或管理员提供的指纹比对。不一致时请取消。"
            // 取消放在默认位置，避免按回车直接信任。
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "指纹一致，继续连接")
        case let .password(target):
            alert.messageText = "输入 \(target.user)@\(target.host) 的密码"
            alert.informativeText = "仅用于本次连接。可在连接设置中保存到钥匙串。"
            field = NSSecureTextField()
        case let .keyPassphrase(path):
            alert.messageText = "输入密钥口令"
            alert.informativeText = path
            field = NSSecureTextField()
        case let .other(text):
            alert.messageText = "服务器要求进一步验证"
            alert.informativeText = String(text.prefix(1000))
            field = NSSecureTextField()
        }
        if let field {
            field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: "继续")
            alert.addButton(withTitle: "取消")
        }
        openAlert = alert
        defer { openAlert = nil }
        let response = await alert.beginSheetModal(for: window)
        if let field { return response == .alertFirstButtonReturn ? field.stringValue : nil }
        return response == .alertSecondButtonReturn ? "" : nil
    }
}
