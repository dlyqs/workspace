import AccountsKit
import AppKit
import ProjectKit
import ProviderClaude
import ProviderCursor
import ProviderOpenAI
import SSHKit
import SwiftUI
import WorkbenchKit
import WorkspaceCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let paths = AppPaths.standard
    private lazy var passwords = PasswordStore()
    private lazy var library = SSHLibrary(store: SSHProfileStore(paths: paths), passwords: passwords)
    private lazy var accounts = makeAccounts()
    private lazy var workbench = makeWorkbench()
    private lazy var projects = ProjectCoordinator(library: ProjectLibrary(paths: paths), workbench: { [unowned self] in workbench })
    private lazy var projectCommands = ProjectCommands(coordinator: projects)

    /// 通过打开文件启动时，文件先于布局恢复送达。
    private var pendingDocuments: [URL]? = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make(workbench: workbench, projects: projectCommands)
        LaunchTimeline.mark("程序就绪")
        workbench.restore()
        NSApp.activate()
        LaunchTimeline.mark("窗口就绪")
        LaunchTimeline.markFirstTerminal(in: workbench)
        let documents = pendingDocuments ?? []
        pendingDocuments = nil
        documents.forEach(projects.openDocument)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        if pendingDocuments != nil { pendingDocuments?.append(contentsOf: files) } else { files.forEach(projects.openDocument) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !workbench.hasWindows { workbench.newWindow(nil) }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let warnings = workbench.closeWarnings + projects.runningOperations
        if !warnings.isEmpty {
            let alert = NSAlert()
            alert.messageText = "退出 Workspace？"
            alert.informativeText = warnings.joined(separator: "\n") + "\n退出后这些程序将结束。"
            alert.addButton(withTitle: "退出")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        Task {
            await workbench.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func makeAccounts() -> AccountsModel {
        let providers: [any AccountProvider] = [
            CodexAccountClient.system(), ClaudeAccountClient.system(), CursorAccountClient.system(runtime: paths.grokRuntimeDirectory),
        ]
        // 官方登录在用户的默认浏览器中完成。
        return AccountsModel(store: AccountStore(paths: paths, providers: providers), services: providers.map(\.service)) { url in
            await MainActor.run { _ = NSWorkspace.shared.open(url) }
        }
    }

    private func makeWorkbench() -> WorkbenchController {
        let workbench = WorkbenchController(
            file: JSONFile(url: paths.layoutFile, version: 1),
            makeContent: { [unowned self] in makeContent($0) },
            makeSidebar: { [unowned self] window in
                let project = projects.model(for: window)
                return NSHostingView(rootView: SidebarView(project: project, model: SidebarModel(library: library, project: project, actions: SidebarActions(
                    newTerminal: { [unowned self] in workbench.newTerminal(nil) },
                    showAccounts: { [unowned self] in showAccounts() },
                    detachAccounts: { [unowned self] in detachAccounts() },
                    connect: { [unowned self] in connect($0) }))))
            },
            makeToolbarView: { [unowned self] in NSHostingView(rootView: ProjectToolbar(model: projects.model(for: $0))) })
        workbench.defaultDirectory = { [unowned self] in projects.directory(of: $0) }
        workbench.onWindowClosed = { [unowned self] in projects.windowClosed($0) }
        return workbench
    }

    private func makeContent(_ panel: PanelDescriptor) -> any PanelContent {
        switch panel.kind {
        case let .terminal(directory): return TerminalPanel(directory: directory)
        case .accounts: return AccountsPanel(model: accounts)
        case .git, .changes, .file:
            return projects.makeContent(panel) ?? MissingPanel(kind: panel.kind, title: "项目", message: "找不到项目文件夹", symbol: "folder.badge.questionmark",
                                                               hint: "它可能已被移走。可关闭此面板，或重新打开文件夹。")
        case let .ssh(id):
            guard let profile = library.profile(id) else { 
                return MissingPanel(kind: panel.kind, title: "VPS", message: "连接配置已删除", symbol: "server.rack", hint: "可关闭此面板，或在侧栏重新添加 VPS。")
            }
            return SSHPanel(profile: profile, environment: SSHEnvironment(
                helper: Self.helperURL,
                savedPassword: { [passwords] in try? passwords.password(profile: $0, target: $1) }))
        }
    }

    private func showAccounts() {
        if let existing = workbench.layout.panels.first(where: { $0.kind == .accounts }) {
            workbench.reveal(existing.id)
        } else {
            workbench.open(.accounts)
        }
    }

    private func detachAccounts() {
        if let existing = workbench.layout.panels.first(where: { $0.kind == .accounts }) {
            workbench.moveToNewWindow(existing.id)
            workbench.reveal(existing.id)
        } else {
            workbench.openWindow(.accounts)
        }
    }

    private func connect(_ profile: SSHProfile) {
        // 恢复后尚未连接的同一配置面板直接复用。编辑过的配置需要新面板才能生效。
        let idle = workbench.layout.panels.first {
            guard let panel = workbench.content($0.id) as? SSHPanel else { return false }
            return panel.session.profile == profile && !panel.session.isActive
        }
        let id = idle?.id ?? workbench.open(.ssh(profileID: profile.id))
        workbench.reveal(id)
        (workbench.content(id) as? SSHPanel)?.connect()
    }

    /// 打包后位于 Contents/Helpers，开发时与主程序同目录。
    private static var helperURL: URL {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/SSHAskPass")
        if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        return Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("SSHAskPass")
    }
}

/// 布局引用的连接配置或项目已不存在。
@MainActor
private final class MissingPanel: PanelContent {
    let view: NSView
    let title: String
    let restorableKind: PanelDescriptor.Kind
    var onChange: (() -> Void)?

    init(kind: PanelDescriptor.Kind, title: String, message: String, symbol: String, hint: String) {
        restorableKind = kind
        self.title = title
        view = NSHostingView(rootView: ContentUnavailableView(message, systemImage: symbol, description: Text(hint)))
    }
}
