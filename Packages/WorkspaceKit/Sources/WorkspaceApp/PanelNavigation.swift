import AppKit
import WorkbenchKit
import WorkspaceCore

extension Launcher {
    /// 只读已挂载的会话和布局描述。列举候选不扫描目录，也不创建后台内容。
    private func describe(_ panel: PanelDescriptor) -> (type: String, detail: String) {
        let source = workbench().content(panel.id)
        func directory(_ terminal: TerminalPanel?, saved: String?) -> String {
            let path = terminal?.session.workingDirectory ?? saved
            return path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "~"
        }
        switch panel.kind {
        case let .project(pane):
            let project = source as? ProjectPanel
            let model = project?.model
            let view = model?.view ?? pane.view
            let type = "项目 · " + view.title
            switch view {
            case .terminal:
                return (type, directory(project?.terminal, saved: pane.directory ?? pane.path))
            case .git:
                let section = (model?.section ?? pane.section) == .log ? "日志" : "变更"
                return (type, [section, model?.reviewPath].compactMap { $0 }.joined(separator: " · "))
            case .files:
                let prefix = pane.path + "/"
                let file = project.map { $0.model.file } ?? pane.file
                let line = model?.viewer.map { ":\($0.currentLine)" } ?? ""
                let path = file.map { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : ($0 as NSString).lastPathComponent }
                return (type, (path ?? "") + line)
            }
        case .ssh: return ("SSH", source?.status?.text ?? (source is SSHPanel ? "已连接" : "未连接"))
        case let .terminal(saved):
            let path = directory(source as? TerminalPanel, saved: saved)
            return ("终端", [path, source?.status?.text].compactMap { $0 }.joined(separator: " · "))
        case .accounts: return ("账号", "")
        case .blank: return ("空白面板", "")
        }
    }

    func searchItems() -> [OpenItem] {
        let desk = workbench()
        let ranks = Dictionary(uniqueKeysWithValues: desk.recentPanels.enumerated().map { ($1, $0) })
        let previous = desk.previousPanelID
        var opened: [OpenItem] = []
        for (windowIndex, window) in desk.layout.windows.enumerated() {
            let other = window.id != desk.focusedWindow
            let label = other ? "其他窗口 \(windowIndex + 1)" : "当前窗口"
            var group: [(rank: Int, item: OpenItem)] = []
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
                    let current = panel.id == desk.focusedPanel ? "当前 · " : panel.id == previous ? "上次 · " : ""
                    let zoom = tab.zoomed.map { $0 == panel.id ? " · 已放大" : " · 切换放大" } ?? ""
                    let name = title == tabName ? "" : " · " + tabName
                    let position = "标签 \(index + 1) · 面板 \(offset + 1)" + name
                    let summary = [detail, position].filter { !$0.isEmpty }.joined(separator: "　")
                    let item = OpenItem(section: .opened, windowLabel: label, symbol: symbol, title: title,
                                        note: current + type + zoom, subtitle: summary,
                                        detail: [label, position, detail, search].filter { !$0.isEmpty }.joined(separator: "\n"),
                                        action: .reveal(panel.id))
                    group.append((ranks[panel.id] ?? Int.max, item))
                }
            }
            let sorted = group.sorted { $0.rank < $1.rank }.map(\.item)
            if other { opened.append(contentsOf: sorted) } else { opened.insert(contentsOf: sorted, at: 0) }
        }
        return opened + items.filter { if case .reveal = $0.action { return false }; return true }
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
            let other = desk.layout.window(containing: id)?.id != desk.focusedWindow
            if let zoom = desk.layout.tab(containing: id)?.zoomed, zoom != id {
                return other ? "↩ 切到其他窗口并放大此面板" : "↩ 放大此面板　⇧⌘↩ 还原分屏"
            }
            return other ? "↩ 切换到其他窗口" : "↩ 切换到此面板"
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

extension Launcher {
    static func projectBadge(_ id: UUID, in desk: WorkbenchController) -> ProjectBadge? {
        guard case .project = desk.layout.panel(id)?.kind else { return nil }
        guard let source = desk.content(id) else {
            return ProjectBadge("", symbol: "questionmark.circle", detail: "尚未打开，Git 状态未知")
        }
        guard let panel = source as? ProjectPanel else {
            return ProjectBadge("", symbol: "folder.badge.questionmark", detail: "项目路径失效", warning: true)
        }
        let model = panel.model, session = model.session
        guard session.isLoaded else { return ProjectBadge("", symbol: "clock", detail: "正在识别仓库") }
        if let problem = session.problem {
            return ProjectBadge("", symbol: "exclamationmark.triangle", detail: problem, warning: true)
        }
        guard session.repository != nil else {
            return session.lostRepository || model.gitUnavailable
                ? ProjectBadge("", symbol: "exclamationmark.triangle", detail: "仓库已失效，请重新检查", warning: true)
                : ProjectBadge("", symbol: "minus.circle", detail: "没有 Git 仓库")
        }
        guard session.isTrusted else { return ProjectBadge("", symbol: "lock", detail: "尚未信任，未读取工作区") }
        guard let status = session.status, !session.refreshingStatus, session.activity == nil else {
            return ProjectBadge("", symbol: "arrow.triangle.2.circlepath", detail: session.activity ?? "正在更新变更")
        }
        let count = session.changedPaths
        let conflict = session.conflicts
        let newTab = model.isPinned && model.view != .git
        let branch = model.branch ?? "Git"
        let total = "\(count)" + (status.isTruncated ? "+" : "")
        let detail = count == 0 && !status.isTruncated ? "无变更" : "\(total) 个文件有变更" + (conflict > 0 ? "，\(conflict) 个冲突" : "")
        let label = count == 0 && !status.isTruncated ? "干净" : total + (conflict > 0 ? " !\(conflict)" : "")
        return ProjectBadge(label, symbol: newTab ? "arrow.up.forward.square" : "arrow.triangle.branch",
                            detail: "\(panel.title) · \(branch) · \(detail)，" + (newTab ? "已固定，在新标签页查看 Git 变更" : "查看 Git 变更"),
                            actionable: true, warning: conflict > 0)
    }

    func openChanges(_ id: UUID) {
        let desk = workbench()
        guard let panel = desk.content(id) as? ProjectPanel, desk.projectBadge?(id)?.actionable == true else { return }
        let model = panel.model
        let target: ProjectPanel
        if model.isPinned && model.view != .git {
            let new = desk.open(.project(ProjectPane(path: model.session.path, view: .git)), inNewTab: true)
            guard let created = desk.content(new) as? ProjectPanel else { return }
            target = created
        } else {
            desk.reveal(id)
            target = panel
        }
        target.model.reviewChanges()
        guard projects.current === target.model, target.model.view == .git, let window = target.view.window else { return }
        window.layoutIfNeeded()
        window.makeFirstResponder(target.focusView)
    }
}
