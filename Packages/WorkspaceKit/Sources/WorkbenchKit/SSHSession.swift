import Foundation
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
@MainActor
public final class SSHSession {
    public enum State: Equatable, Sendable {
        case disconnected
        case connecting
        case running
        case ended(code: Int32?)
        case failed(String)
    }

    public let terminal = TerminalSession()
    public let profile: SSHProfile
    public private(set) var state: State = .disconnected { didSet { onStateChange?(state) } }
    public var onStateChange: ((State) -> Void)?
    /// 提示由所在窗口呈现。未设置时视为取消。
    public var ask: (@MainActor (SSHQuestion) async -> String?)?

    private let environment: SSHEnvironment
    private var broker: AskPassBroker?
    private var attempt = 0

    public init(profile: SSHProfile, environment: SSHEnvironment) {
        self.profile = profile
        self.environment = environment
        terminal.onStateChange = { [weak self] in self?.terminalChanged($0) }
    }

    public var isActive: Bool { state == .connecting || state == .running }

    public func connect() async {
        guard !isActive else { return }
        attempt += 1
        let current = attempt
        state = .connecting
        do {
            let target = try await environment.command.resolve(profile)
            // 展开配置期间用户可能已关闭面板。
            guard current == attempt, state == .connecting else { return }
            let broker = try AskPassBroker(
                target: target, helper: environment.helper,
                savedPassword: { [environment, id = profile.id] in environment.savedPassword(id, target) },
                ask: { [weak self] question in await self?.ask?(question) })
            var spec = LaunchSpec(executable: SSHCommand.executable, arguments: try environment.command.arguments(for: profile))
            spec.environment.merge(broker.environment) { _, new in new }
            self.broker = broker
            guard terminal.launch(spec), case let .running(pid) = terminal.state else {
                broker.close()
                state = .failed("无法启动 ssh")
                return
            }
            broker.attach(pid: pid)
        } catch is SSHProfile.Problem {
            state = .failed("连接配置无效，请检查主机、端口、用户和密钥路径")
        } catch SSHCommandError.configuration {
            state = .failed("无法读取 SSH 配置，请检查 ~/.ssh/config")
        } catch {
            state = .failed("无法准备连接，请重试")
        }
    }

    public func close() async {
        attempt += 1
        broker?.close()
        broker = nil
        await terminal.close()
        if isActive { state = .disconnected }
    }

    private func terminalChanged(_ value: TerminalState) {
        switch value {
        case .idle: break
        case .running: state = .running
        case let .exited(code):
            broker?.close()
            broker = nil
            state = .ended(code: code)
        }
    }
}
