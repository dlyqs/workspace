import Foundation
import Observation
import SSHKit
import TerminalKit

public struct SSHEnvironment: Sendable {
    public var command: SSHCommand
    public var helper: URL
    public var savedPassword: @Sendable (_ profile: UUID, _ target: SSHTarget) -> String?

    public init(command: SSHCommand = SSHCommand(), helper: URL,
                savedPassword: @escaping @Sendable (_ profile: UUID, _ target: SSHTarget) -> String?) {
        self.command = command
        self.helper = helper
        self.savedPassword = savedPassword
    }
}

/// 一个 SSH 面板的连接。断开后停在原处，由用户决定是否重连，不重放任何输入。
@MainActor @Observable
public final class SSHSession {
    public enum State: Equatable, Sendable {
        case disconnected
        case connecting
        case verifyingHost
        case authenticating
        case running
        case ended(code: Int32?)
        case failed(String)
    }

    public let terminal = TerminalSession()
    public let profile: SSHProfile
    public private(set) var state: State = .disconnected { didSet { onStateChange?(state) } }
    @ObservationIgnored public var onStateChange: ((State) -> Void)?
    /// 提示由所在窗口呈现。未设置时视为取消。
    @ObservationIgnored public var ask: (@MainActor (SSHQuestion) async -> String?)?

    private let environment: SSHEnvironment
    @ObservationIgnored private var broker: AskPassBroker?
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var receivedOutput = false
    public private(set) var cancelled = false

    public init(profile: SSHProfile, environment: SSHEnvironment) {
        self.profile = profile
        self.environment = environment
        terminal.onStateChange = { [weak self] in self?.terminalChanged($0) }
    }

    public var isActive: Bool {
        switch state {
        case .connecting, .verifyingHost, .authenticating, .running: true
        case .disconnected, .ended, .failed: false
        }
    }

    /// 仅反映进程、AskPass 和输出事件，不从服务器返回的文字推断认证成功。
    public var summary: String {
        switch state {
        case .disconnected: "未连接"
        case .connecting: "正在连接"
        case .verifyingHost: "等待核对主机指纹"
        case .authenticating: "等待认证"
        case .running: "SSH 运行中"
        case .ended: cancelled ? "已取消连接" : "已断开"
        case .failed: "连接失败"
        }
    }

    public func connect() async {
        guard !isActive else { return }
        attempt += 1
        let current = attempt
        receivedOutput = false
        cancelled = false
        state = .connecting
        do {
            let target = try await environment.command.resolve(profile)
            // 展开配置期间用户可能已关闭面板。
            guard current == attempt, state == .connecting else { return }
            let broker = try AskPassBroker(
                target: target, helper: environment.helper,
                savedPassword: { [environment, id = profile.id] in environment.savedPassword(id, target) },
                ask: { [weak self] question in await self?.respond(to: question, attempt: current) })
            var spec = LaunchSpec(executable: SSHCommand.executable, arguments: try environment.command.arguments(for: profile))
            spec.environment.merge(broker.environment) { _, new in new }
            self.broker = broker
            guard terminal.launch(spec), case let .running(pid) = terminal.state else {
                broker.close()
                state = .failed("无法启动 ssh")
                return
            }
            broker.attach(pid: pid)
        } catch {
            guard current == attempt else { return }
            switch error {
            case is SSHProfile.Problem: state = .failed("连接配置无效，请检查主机、端口、用户和密钥路径")
            case SSHCommandError.configuration: state = .failed("无法读取 SSH 配置，请检查 ~/.ssh/config")
            default: state = .failed("无法准备连接，请重试")
            }
        }
    }

    private func respond(to question: SSHQuestion, attempt current: Int) async -> String? {
        guard attempt == current, isActive else { return nil }
        if case .verifyHost = question { state = .verifyingHost } else { state = .authenticating }
        let response = await ask?(question)
        guard attempt == current, isActive else { return nil }
        cancelled = response == nil
        state = receivedOutput ? .running : .connecting
        return response
    }

    public func cancelConnection() async {
        guard state == .connecting else { return }
        cancelled = true
        await close()
    }

    public func close() async {
        attempt += 1
        let current = attempt
        broker?.close()
        broker = nil
        await terminal.close()
        if attempt == current, isActive { state = cancelled ? .ended(code: nil) : .disconnected }
    }

    private func terminalChanged(_ value: TerminalState) {
        switch value {
        case .idle: break
        case .running:
            let current = attempt
            terminal.onNextOutput { [weak self] in
                guard let self, attempt == current, isActive else { return }
                receivedOutput = true
                if state == .connecting { state = .running }
            }
        case let .exited(code):
            broker?.close()
            broker = nil
            state = .ended(code: code)
        }
    }
}
