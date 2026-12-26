import AppKit
import WorkbenchKit
import WorkspaceCore

extension Launcher {
    /// 只读取已创建的内容和 v2 描述。不能为后台面板创建内容或取终端的当前目录。
    private func describe(_ panel: PanelDescriptor) -> (type: String, detail: String) {
        let source = workbench().content(panel.id)
        switch panel.kind {
        case let .project(pane):
            let project = source as? ProjectPanel
            let view = project?.model.view ?? pane.view
            let file = project.map { $0.model.file } ?? pane.file
            let prefix = pane.path + "/"
            let path = file.map { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : ($0 as NSString).lastPathComponent }
            return ("项目 · " + view.title, path ?? "")
        case .ssh: return ("SSH", source?.status?.text ?? (source is SSHPanel ? "已连接" : "未连接"))
        case .terminal: return ("终端", source?.status?.text ?? "")
        case .accounts: return ("账号", "")
        case .blank: return ("空白面板", "")
        }
    }

    func searchItems() -> [OpenItem] {
        let desk = workbench()
        let ranks = Dictionary(uniqueKeysWithValues: desk.recentPanels.enumerated().map { ($1, $0) })
        var opened: [(otherWindow: Bool, rank: Int, item: OpenItem)] = []
        for (windowIndex, window) in desk.layout.windows.enumerated() {
            let other = window.id != desk.focusedWindow
            let location = other ? "macOS 窗口 \(windowIndex + 1) · " : ""
            for (index, tab) in window.tabs.enumerated() {
                let tabName = desk.tabTitle(tab)
                for (offset, panel) in tab.panels.enumerated() {
                    let (type, detail) = describe(panel)
                    let title = desk.panelTitle(panel)
                    let symbol: String
                    var search = ""
                    switch panel.kind {
                    case let .project(pane): symbol = "folder"; search = pane.path
                    case .terminal: symbol = "terminal"
                    case .ssh: symbol = "server.rack"
                    case .accounts: symbol = "person.crop.circle"
                    case .blank: symbol = "rectangle"
                    }
                    let current = panel.id == desk.focusedPanel ? "当前 · " : ""
                    let name = title == tabName ? "" : " · " + tabName
                    let position = "\(location)标签 \(index + 1)\(name) · 面板 \(offset + 1)"
                    let summary = detail.isEmpty ? position : position + "　" + detail
                    let item = OpenItem(section: .opened, symbol: symbol, title: title, note: current + type,
                                        subtitle: summary, detail: [position, detail, search].filter { !$0.isEmpty }.joined(separator: "\n"),
                                        action: .reveal(panel.id))
                    opened.append((other, ranks[panel.id] ?? Int.max, item))
                }
            }
        }
        let sorted = opened.sorted { lhs, rhs in
            if lhs.otherWindow != rhs.otherWindow { return !lhs.otherWindow }
            return lhs.rank < rhs.rank
        }
        let choices = items.filter { if case .reveal = $0.action { return false }; return true }
        return choices.filter { $0.section == .create } + sorted.map(\.item) + choices.filter { $0.section != .create }
    }

    func tabItems() -> [OpenItem] {
        let desk = workbench()
        guard let id = desk.focusedWindow, let window = desk.layout.window(id) else { return [] }
        return window.tabs.enumerated().map { index, tab in
            let names = tab.panels.map { panel in
                let (type, detail) = describe(panel)
                let name = desk.panelTitle(panel)
                let prefix = name == desk.tabTitle(tab) || name == type ? "" : name
                return [prefix, type, detail].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            let issues = desk.issues(in: tab)
            let summary = issues.isEmpty ? names : issues
            let current = tab.id == window.activeTab ? "当前 · " : ""
            return OpenItem(section: .tabs, symbol: issues.isEmpty ? "rectangle.on.rectangle" : "exclamationmark.triangle.fill",
                            title: "\(index + 1)　" + desk.tabTitle(tab), note: "\(current)\(names.count) 个面板",
                            subtitle: summary.isEmpty ? "空标签页" : summary.joined(separator: "　·　"),
                            detail: (issues + names).joined(separator: "\n"), action: .tab(tab.id))
        }
    }

    func hint(for item: OpenItem) -> String {
        let desk = workbench()
        let destination = desk.destination()
        let newTab = destination == "当前空标签页" || destination == "新标签页" || destination == "新 macOS 窗口" ? "" : "　⌘↩ 新标签页"
        switch item.action {
        case let .reveal(id):
            if case .ssh = desk.layout.panel(id)?.kind { return "↩ 切换到已有 SSH 面板，不发起连接" }
            return "↩ 切换到已有面板"
        case .tab: return "↩ 切换标签页"
        case .navigation: return "↩ 执行「\(item.title)」"
        case .addServer: return "↩ 添加服务器配置"
        case .accounts where desk.layout.panels.contains(where: { $0.kind == .accounts }): return "↩ 切换到已有账号总览"
        case let .server(id):
            if let profile = servers.profile(id), idleServer(profile) != nil {
                return "↩ 在已有面板连接　⌘↩ 在新标签页连接"
            }
            return "↩ 连接服务器 · " + destination + newTab
        case .chooseFolder: return "↩ 选择文件夹 · 已打开则切换，否则" + destination + newTab
        default: return "↩ 打开 · " + destination + newTab
        }
    }

    // 只从主菜单选取明确允许的导航与排版操作。分屏也可能启动 SSH，不能加入。
    private func navigationCommands() -> [(key: String, item: NSMenuItem)] {
        guard let navigationMenu else { return [] }
        let allowed: Set<Selector> = [
            #selector(WorkbenchController.previousPanel(_:)), #selector(WorkbenchController.allTabs(_:)),
            #selector(WorkbenchController.selectTab(_:)), #selector(WorkbenchController.toggleZoom(_:)),
            #selector(WorkbenchController.equalizePanels(_:)), #selector(WorkbenchController.focusLeft(_:)),
            #selector(WorkbenchController.focusRight(_:)), #selector(WorkbenchController.focusUp(_:)),
            #selector(WorkbenchController.focusDown(_:)), #selector(ProjectCommands.goBack(_:)),
            #selector(ProjectCommands.goForward(_:)), #selector(ProjectCommands.previousRegion(_:)),
            #selector(ProjectCommands.locateFile(_:)), #selector(ProjectCommands.cycleMarkdown(_:)),
        ]
        var result: [(String, NSMenuItem)] = []
        func visit(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { visit(submenu) }
                guard let action = item.action, allowed.contains(action),
                      let target = item.target as? NSMenuItemValidation,
                      target.validateMenuItem(item) else { continue }
                result.append(("\(NSStringFromSelector(action))-\(item.tag)", item))
            }
        }
        visit(navigationMenu)
        return result
    }

    func navigationItems() -> [OpenItem] {
        navigationCommands().map { key, item in
            let modifiers: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            let symbols = modifiers.filter { item.keyEquivalentModifierMask.contains($0.0) }.map(\.1).joined()
            let special = ["\r": "↩", "\u{f700}": "↑", "\u{f701}": "↓", "\u{f702}": "←", "\u{f703}": "→"]
            let shortcut = item.keyEquivalent.isEmpty ? "" : symbols + (special[item.keyEquivalent] ?? item.keyEquivalent.uppercased())
            return OpenItem(section: .navigation, symbol: "command", title: item.title, note: shortcut, action: .navigation(key))
        }
    }

    func performNavigation(_ key: String) {
        guard let item = navigationCommands().first(where: { $0.key == key })?.item,
              let action = item.action, let target = item.target else { return }
        NSApplication.shared.sendAction(action, to: target, from: item)
    }
}
