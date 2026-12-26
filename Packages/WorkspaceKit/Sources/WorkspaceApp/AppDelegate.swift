import AccountsKit
import AppKit
import ProjectKit
import ProviderAntigravity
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
    private lazy var launcher = Launcher(servers: library, projects: projects, workbench: { [unowned self] in workbench })
    private lazy var search = SearchPalette(launcher: launcher)
    private var files: FilePalette { search.files }
    private lazy var projectCommands = ProjectCommands(coordinator: projects)

    /// 通过打开文件启动时，文件先于布局恢复送达。
    private var pendingDocuments: [URL]? = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make(workbench: workbench, projects: projectCommands)
        launcher.navigationMenu = NSApp.mainMenu
        LaunchTimeline.mark("程序就绪")
        launcher.installNavigation()
        let targets = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        workbench.restore(allowStart: pendingDocuments?.isEmpty == true && targets.isEmpty)
        NSApp.activate()
        LaunchTimeline.mark("窗口就绪")
        LaunchTimeline.markFirstTerminal(in: workbench)
        let documents = pendingDocuments ?? []
        pendingDocuments = nil
        documents.forEach(projects.openDocument)
        accounts.watchLocalLogins()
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
            let alert = NSAlert.confirming("退出 Workspace 并关闭所有窗口？",
                                           detail: warnings.joined(separator: "\n") + "\n退出会中断这些程序、连接或操作。", action: "退出")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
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
        // Claude Code 能直接读取，排在需要授权的 Claude 应用之前。两处是同一账号时就不必授权。
        let sources: [any LocalAccountSource] = [
            CodexLocalSource.system(), ClaudeCodeSource.system(workDirectory: paths.localProbeDirectory),
            ClaudeAppSource.system(), CursorAppSource.system(), AntigravitySource.system(workDirectory: paths.localProbeDirectory),
        ]
        // 单独登录在用户的默认浏览器中完成。
        return AccountsModel(store: AccountStore(paths: paths, providers: providers, sources: sources), services: providers.map(\.service)) { url in
            await MainActor.run { _ = NSWorkspace.shared.open(url) }
        }
    }

    private func makeWorkbench() -> WorkbenchController {
        let workbench = WorkbenchController(store: LayoutStore(paths: paths), makeContent: { [unowned self] in makeContent($0) })
        workbench.makeEmptyTab = { [unowned self] in
            let model = OpenListModel(launcher: launcher)
            return OpenListHost(model: model, content: EmptyTabView(model: model) { [unowned self] in self.workbench.search(nil) })
        }
        workbench.describe = { [unowned self] in describe($0) }
        workbench.panelCommands = { [unowned self] in projects.commands(for: $0) }
        workbench.showSearch = { [unowned self] in
            files.close()
            search.toggle(over: $0)
        }
        workbench.showTabs = { [unowned self] in
            files.close()
            search.toggle(over: $0, tabsOnly: true)
        }
        workbench.showFileSearch = { [unowned self] in
            search.close()
            files.toggle($0)
        }
        workbench.showTextSearch = { [unowned self] in
            search.close()
            files.toggle($0, text: true)
        }
        workbench.onLayoutChange = { [unowned self] in
            files.checkOrigin()
            launcher.layoutChanged()
        }
        return workbench
    }

    private func describe(_ kind: PanelDescriptor.Kind) -> String {
        switch kind {
        case let .terminal(directory): directory.map { ($0 as NSString).lastPathComponent } ?? "终端"
        case .accounts: "账号"
        case .blank: "新面板"
        case let .ssh(id): library.profile(id)?.displayName ?? "服务器"
        case let .project(pane): (pane.path as NSString).lastPathComponent
        }
    }

    private func makeContent(_ panel: PanelDescriptor) -> any PanelContent {
        switch panel.kind {
        case let .terminal(directory): return TerminalPanel(directory: directory)
        case .accounts: return AccountsPanel(model: accounts)
        case .blank: return BlankPanel(id: panel.id, launcher: launcher, workbench: { [unowned self] in workbench })
        case .project:
            return projects.makeContent(panel) ?? MissingPanel(kind: panel.kind, title: describe(panel.kind), message: "找不到项目文件夹", symbol: "folder.badge.questionmark",
                                                               hint: "它可能已被移走。可关闭此面板，或重新打开文件夹。")
        case let .ssh(id):
            guard let profile = library.profile(id) else {
                return MissingPanel(kind: panel.kind, title: "服务器", message: "连接配置已删除", symbol: "server.rack", hint: "可关闭此面板，或在新面板中重新添加服务器。")
            }
            return SSHPanel(profile: profile, environment: SSHEnvironment(
                helper: Self.helperURL,
                savedPassword: { [passwords] in try? passwords.password(profile: $0, target: $1) }))
        }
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
