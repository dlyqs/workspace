import AppKit
import Observation
import ProjectKit
import SSHKit
import WorkbenchKit
import WorkspaceCore

/// 打开列表中的一项。新面板、空标签页和 ⌘P 显示同一份列表。
struct OpenItem: Identifiable, Equatable {
    enum Section: String {
        case opened = "已打开", tabs = "全部标签", navigation = "操作"
        case create = "新建", projects = "项目", servers = "服务器", accounts = "账号"
    }
    enum Action: Hashable {
        case terminal, chooseFolder, addServer, accounts
        case reveal(UUID), tab(UUID), navigation(String)
        /// `again` 表示项目已打开，另开一个面板。
        case project(path: String, again: Bool)
        case server(UUID)
    }

    var section: Section
    var windowLabel: String?
    var heading: String { windowLabel ?? section.rawValue }
    var symbol: String
    var title: String
    var note = ""
    var subtitle = ""
    /// 不直接显示、但可用于筛选和提示的内容。
    var detail = ""
    /// 连接前复核列表中的配置，避免旧条目连接到编辑后的目标。
    var server: SSHProfile?
    var action: Action

    var id: Action { action }
    var help: String {
        if case .server = action { return "连接服务器。可在更多操作中编辑并查看主机和用户" }
        return detail
    }
    var spokenLabel: String { [title, note, subtitle].filter { !$0.isEmpty }.joined(separator: "，") }
}

/// 除打开之外的操作，显示在“⋯”和右键菜单中。
struct OpenCommand: Identifiable {
    var title: String
    var isDestructive = false
    var perform: @MainActor () -> Void
    var id: String { title }
}

/// 打开入口的全部内容与操作。
@MainActor @Observable
final class Launcher {
    let servers: SSHLibrary
    @ObservationIgnored let projects: ProjectCoordinator
    @ObservationIgnored weak var navigationMenu: NSMenu?
    @ObservationIgnored var presentConfirmation: (NSAlert, NSWindow, @escaping @MainActor () -> Void) -> Void = { alert, parent, confirm in
        alert.beginSheetModal(for: parent) { if $0 == .alertSecondButtonReturn { confirm() } }
    }
    @ObservationIgnored let workbench: () -> WorkbenchController
    /// 已打开的项目与其首个窗口，随布局更新。
    private(set) var openProjects: [Opened] = []
    struct Opened: Equatable { var path: String; var panel: UUID }

    init(servers: SSHLibrary, projects: ProjectCoordinator, workbench: @escaping () -> WorkbenchController) {
        self.servers = servers
        self.projects = projects
        self.workbench = workbench
    }

    func layoutChanged() {
        var found: [Opened] = []
        for panel in workbench().layout.panels {
            if case let .project(pane) = panel.kind, !found.contains(where: { $0.path == pane.path }) { found.append(Opened(path: pane.path, panel: panel.id)) }
        }
        if found != openProjects { openProjects = found }
    }

    // MARK: 列表

    /// `query` 以空格分隔，各部分都要匹配。
    func items(matching query: String = "") -> [OpenItem] { filter(items, matching: query) }

    func filter(_ items: [OpenItem], matching query: String) -> [OpenItem] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return items.filter { item in
            words.allSatisfy { word in [item.title, item.note, item.subtitle, item.detail, item.section.rawValue, item.heading].contains { $0.localizedStandardContains(word) } }
        }
    }

    var items: [OpenItem] {
        var result = [
            OpenItem(section: .create, symbol: "terminal", title: "终端", action: .terminal),
            OpenItem(section: .create, symbol: "folder.badge.plus", title: "打开文件夹", action: .chooseFolder),
        ]
        // 从访达打开的文件夹不在最近项目中，打开期间同样列出。
        let recent = projects.library.records.map(\.path)
        for path in recent + openProjects.map(\.path).filter({ !recent.contains($0) }) {
            let name = (path as NSString).lastPathComponent, place = (path as NSString).abbreviatingWithTildeInPath
            let opened = openProjects.first { $0.path == path }
            if let opened {
                result.append(OpenItem(section: .projects, symbol: "arrow.right.square", title: name, note: "已打开，切换过去", detail: place, action: .reveal(opened.panel)))
            }
            result.append(OpenItem(section: .projects, symbol: "folder", title: name, note: opened == nil ? place : "另开新面板", detail: place,
                                   action: .project(path: path, again: opened != nil)))
        }
        if !servers.profiles.isEmpty {
            let desk = workbench()
            let sessions = desk.layout.panels.compactMap { (desk.content($0.id) as? SSHPanel)?.session }
            for server in servers.profiles {
                let matches = sessions.filter { $0.profile == server }
                let status = matches.first(where: { $0.isActive })?.summary ?? matches.first?.summary ?? "未连接"
                let keywords = [server.host, server.user].compactMap { $0 }.joined(separator: " ")
                result.append(OpenItem(section: .servers, symbol: "server.rack", title: server.displayName,
                                       note: status, detail: keywords, server: server, action: .server(server.id)))
            }
        }
        result.append(OpenItem(section: .servers, symbol: "plus", title: "添加服务器", action: .addServer))
        result.append(OpenItem(section: .accounts, symbol: "person.crop.circle", title: "账号总览", action: .accounts))
        return result
    }

    func commands(for item: OpenItem) -> [OpenCommand] {
        switch item.action {
        case let .project(path, again: false):
            return [OpenCommand(title: "从列表移除", isDestructive: true) { [weak self] in self?.confirmForget(path) }]
        case let .server(id):
            guard let profile = servers.profile(id), profile == item.server else { return [] }
            return [OpenCommand(title: "连接") { [weak self] in
                        guard self?.servers.profile(id) == profile else { return }
                        self?.connect(profile)
                    },
                    OpenCommand(title: "编辑") { [weak self] in self?.edit(profile) },
                    OpenCommand(title: "删除", isDestructive: true) { [weak self] in self?.confirmDelete(profile) }]
        case .accounts: return [OpenCommand(title: "在新 macOS 窗口打开") { [weak self] in self?.detachAccounts() }]
        default: return []
        }
    }

    // MARK: 打开

    func perform(_ action: OpenItem.Action, inNewTab: Bool = false) {
        switch action {
        case .terminal: workbench().open(.terminal(directory: nil), inNewTab: inNewTab)
        case .chooseFolder: projects.chooseFolder(inNewTab: inNewTab)
        case .addServer: edit(nil)
        case .accounts: showAccounts(inNewTab: inNewTab)
        case let .reveal(panel): workbench().reveal(panel)
        case let .tab(id):
            if workbench().layout.window(ofTab: id)?.id == workbench().focusedWindow { workbench().activateTab(id) }
        case let .navigation(key): performNavigation(key)
        case let .project(path, again):
            if !projects.open(path, reuses: !again, inNewTab: inNewTab) { report("无法打开文件夹", path + "\n请检查位置和访问权限，或按 ⌘O 重新选择。") }
        case let .server(id): if let profile = servers.profile(id) { connect(profile, inNewTab: inNewTab) }
        }
    }

    private var accountsPanel: UUID? { workbench().layout.panels.first { $0.kind == .accounts }?.id }

    /// 账号总览只有一个，已打开时切换过去。
    private func showAccounts(inNewTab: Bool) {
        if let accountsPanel { workbench().reveal(accountsPanel) } else { workbench().open(.accounts, inNewTab: inNewTab) }
    }

    private func detachAccounts() {
        guard let accountsPanel else { workbench().openWindow(.accounts); return }
        workbench().moveToNewWindow(accountsPanel)
        workbench().reveal(accountsPanel)
    }

    func idleServer(_ profile: SSHProfile) -> UUID? {
        let workbench = workbench()
        // 恢复后尚未连接的同一配置面板直接复用。编辑过的配置需要新面板才能生效。
        return workbench.layout.panels.first {
            // 后台标签页中的面板可能还没有创建内容。
            guard let panel = workbench.content($0.id) as? SSHPanel else { return workbench.content($0.id) == nil && $0.kind == .ssh(profileID: profile.id) }
            return panel.session.profile == profile && !panel.session.isActive
        }?.id
    }

    func connect(_ profile: SSHProfile, inNewTab: Bool = false) {
        let workbench = workbench()
        let idle = inNewTab ? nil : idleServer(profile)
        let id = idle ?? workbench.open(.ssh(profileID: profile.id), inNewTab: inNewTab)
        workbench.reveal(id)
        (workbench.content(id) as? SSHPanel)?.connect()
    }

    // MARK: 服务器配置

    func edit(_ profile: SSHProfile?) {
        guard let window = hostWindow else { return }
        presentSheet(in: window) { SSHProfileForm(draft: SSHProfileDraft(library: servers, original: profile, finish: $0)) }
    }

    private func confirmForget(_ path: String) {
        guard let window = hostWindow, let record = projects.library.records.first(where: { $0.path == path }) else { return }
        let alert = NSAlert.confirming("从最近项目移除“\(record.name)”？",
                                       detail: path + "\n同时清除本项目的最近文件、信任和目录展开记录。磁盘上的文件不受影响。", action: "移除")
        presentConfirmation(alert, window) { [weak self] in
            guard let self, !openProjects.contains(where: { $0.path == path }),
                  projects.library.records.contains(record) else { return }
            projects.library.forget(path)
        }
    }

    private func confirmDelete(_ profile: SSHProfile) {
        guard let window = hostWindow else { return }
        let alert = NSAlert.confirming("删除服务器“\(profile.displayName)”？",
                                       detail: "将删除此配置和钥匙串中的密码。已打开的连接不受影响。", action: "删除")
        presentConfirmation(alert, window) { [weak self] in
            guard let self, servers.profile(profile.id) == profile else { return }
            delete(profile.id)
        }
    }

    private func delete(_ id: UUID) {
        do { try servers.delete(id) } catch {
            // 上一个对话框关闭后再显示。
            Task { report("无法删除", "请解锁钥匙串后重试。") }
        }
    }

    private func report(_ title: String, _ detail: String) {
        guard let window = hostWindow else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.beginSheetModal(for: window)
    }

    /// 对话框所附的窗口。没有打开的窗口时先新建一个。
    private var hostWindow: NSWindow? {
        if !workbench().hasWindows { workbench().newWindow(nil) }
        return workbench().focusedWindow.flatMap(workbench().window)
    }
}

/// 一处打开列表的筛选与选中状态。
@MainActor @Observable
final class OpenListModel {
    let launcher: Launcher
    /// 空查询优先选上一个面板，输入关键词后选首个匹配项。
    @ObservationIgnored let isSearch: Bool
    let tabsOnly: Bool
    // 浮层打开时固定候选身份，不能因后台标题变化把回车投到另一行。
    private let snapshot: [OpenItem]?
    private let initialSelection: Int?
    private(set) var problem: String?
    @ObservationIgnored var onProblem: ((String) -> Void)?
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            problem = nil
            selection = query.isEmpty ? initialSelection : (isSearch ? 0 : nil)
        }
    }
    private(set) var selection: Int?
    var hovered: OpenItem.Action?
    /// 打开前调用，用于关闭浮层。
    @ObservationIgnored var willOpen: () -> Void = {}
    @ObservationIgnored var onCancel: (() -> Void)?
    /// 方向键改变选中项后调用。
    @ObservationIgnored var onMove: ((OpenItem) -> Void)?

    init(launcher: Launcher, isSearch: Bool = false, tabsOnly: Bool = false) {
        self.tabsOnly = tabsOnly
        snapshot = tabsOnly ? launcher.tabItems() : (isSearch ? launcher.searchItems() : nil)
        self.launcher = launcher
        self.isSearch = isSearch
        if isSearch, !tabsOnly, let previous = launcher.workbench().previousPanelID {
            initialSelection = snapshot?.firstIndex { $0.action == .reveal(previous) } ?? 0
        } else {
            initialSelection = isSearch ? 0 : nil
        }
        selection = initialSelection
    }

    var items: [OpenItem] {
        guard let snapshot else { return launcher.items(matching: query) }
        if !tabsOnly, query.hasPrefix(">") {
            return launcher.filter(launcher.navigationItems(), matching: String(query.dropFirst()))
        }
        return launcher.filter(snapshot, matching: query)
    }

    var emptyTitle: String {
        if tabsOnly { return "没有匹配的标签页" }
        return query.hasPrefix(">") ? "没有匹配的可用操作" : "没有匹配的面板或打开项"
    }

    var hint: String {
        if let problem { return problem }
        guard let selected else { return "Esc 取消" }
        return launcher.hint(for: selected)
    }
    var selected: OpenItem? {
        let items = items
        return selection.flatMap { items.isEmpty ? nil : items[min($0, items.count - 1)] }
    }

    func move(_ step: Int) {
        let items = items
        guard !items.isEmpty else { return }
        problem = nil
        let next = selection.map { min($0, items.count - 1) + step } ?? (step > 0 ? 0 : -1)
        selection = (next + items.count) % items.count
        onMove?(items[selection!])
    }

    func open(_ item: OpenItem, inNewTab: Bool = false) {
        // 检查旧快照中的身份，关闭浮层后才允许改变焦点。
        let desk = launcher.workbench()
        switch item.action {
        case let .server(id) where item.server == nil || item.server != launcher.servers.profile(id):
            return unavailable("连接配置已变更，请重新打开列表并核对服务器")
        case let .reveal(id) where desk.layout.panel(id) == nil:
            return unavailable("面板已关闭，请选择其他面板或按 Esc 返回")
        case let .tab(id):
            guard let window = desk.layout.window(ofTab: id), window.id == desk.focusedWindow else {
                return unavailable("标签页已关闭，请重新选择或按 Esc 返回")
            }
        default: break
        }
        willOpen()
        reset()
        launcher.perform(item.action, inNewTab: inNewTab)
    }

    func unavailable(_ message: String) {
        problem = message
        onProblem?(message)
    }

    func run(_ command: OpenCommand) {
        willOpen()
        command.perform()
    }

    /// 键盘操作。未处理时返回 false。
    func handle(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): if let selected { open(selected) }
        case #selector(NSResponder.cancelOperation(_:)):
            if let onCancel { onCancel() } else { reset() }
        default: return false
        }
        return true
    }

    /// ⌘回车在新标签页打开。
    func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, ["\r", "\u{3}"].contains(event.charactersIgnoringModifiers),
              let selected else { return false }
        open(selected, inNewTab: true)
        return true
    }

    private func reset() {
        hovered = nil
        query = ""
        problem = nil
        selection = initialSelection
    }
}
