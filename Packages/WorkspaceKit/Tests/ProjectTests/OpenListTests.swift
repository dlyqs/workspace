import AppKit
@testable import SSHKit
import SwiftUI
import Testing
@testable import WorkspaceApp
import TerminalKit
@testable import WorkbenchKit
import WorkspaceCore

/// 此组只保存非密码配置，始终隔离系统钥匙串。
private struct OfflinePasswords: SSHPasswordStorage {
    func password(profile: UUID, target: SSHTarget) throws -> String? { nil }
    func save(_ password: String, profile: UUID, target: SSHTarget) throws { Issue.record("不应保存密码") }
    func removeAll(profile: UUID) throws {}
}

/// 打开列表、搜索与菜单。窗口只在内存中创建，从不显示，也不连接服务器。
@Suite(.serialized) @MainActor struct OpenList {
    @MainActor final class App {
        let servers: SSHLibrary
        private(set) var workbench: WorkbenchController!
        private(set) var projects: ProjectCoordinator!
        private(set) var launcher: Launcher!

        init(_ box: Fixture, offlineServer: SSHProfile? = nil, preferences: UserDefaults = .standard, allowStart: Bool = true) {
            let paths = AppPaths(root: box.root.appendingPathComponent("support"))
            servers = SSHLibrary(store: SSHProfileStore(paths: paths), passwords: OfflinePasswords(),
                                 command: SSHCommand(extraArguments: ["-F", "none"]))
            projects = ProjectCoordinator(library: box.library) { [unowned self] in workbench }
            launcher = Launcher(servers: servers, projects: projects) { [unowned self] in workbench }
            workbench = WorkbenchController(store: LayoutStore(paths: paths), showsWindows: false, preferences: preferences, makeContent: { [unowned self] in
                switch $0.kind {
                case let .terminal(directory): TerminalPanel(directory: directory)
                case .project: projects.makeContent($0)!
                case .blank: BlankPanel(id: $0.id, launcher: launcher) { [unowned self] in workbench }
                case let .ssh(id) where offlineServer?.id == id:
                    SSHPanel(profile: offlineServer!, environment: SSHEnvironment(helper: box.root, savedPassword: { _, _ in nil }))
                default: Placeholder($0.kind)
                }
            })
            workbench.makeEmptyTab = { [unowned self] in
                let model = OpenListModel(launcher: launcher)
                return OpenListHost(model: model, content: EmptyTabView(model: model) {})
            }
            workbench.onLayoutChange = { [unowned self] in launcher.layoutChanged() }
            launcher.installNavigation()
            workbench.restore(allowStart: allowStart)
        }

        var kinds: [PanelDescriptor.Kind] { workbench.layout.panels.map(\.kind) }
        var tabs: Int { workbench.layout.windows[0].tabs.count }
        func titles(_ query: String) -> [String] { launcher.items(matching: query).map(\.title) }
    }

    private final class Placeholder: PanelContent {
        let view = NSView(), title = "占位", restorableKind: PanelDescriptor.Kind
        var onChange: (() -> Void)?
        init(_ kind: PanelDescriptor.Kind) { restorableKind = kind }
    }

    private func key(_ characters: String, _ modifiers: NSEvent.ModifierFlags = .command) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                                      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0))
    }

    @Test func itemsFilterAndTrackOpenProjects() async throws {
        try await withFixture { box in
            let app = App(box)
            #expect(app.titles("") == ["终端", "打开文件夹", "添加服务器", "账号总览"])
            app.projects.open(box.project.path)
            let panel = try #require(app.workbench.focusedPanel)
            try await app.servers.save(SSHProfile(name: "Tōkyō 构建机", host: "192.0.2.1", user: "ops", authentication: .agent), password: nil)
            #expect(app.launcher.items(matching: "示例").map(\.action) == [.reveal(panel), .project(path: box.project.path, again: true)])
            let server = try #require(app.launcher.items(matching: "OPS").first)
            #expect(server.note == "未连接")
            #expect(!server.spokenLabel.contains("192.0") && !server.help.contains("ops") && !server.help.contains("192.0"))
            let unnamed = SSHProfile(name: "server.example", host: "server.example", authentication: .agent)
            #expect(!unnamed.displayName.contains(unnamed.host))
            #expect(app.titles("tokyo") == ["Tōkyō 构建机"] && app.titles("构建 192.0") == ["Tōkyō 构建机"] && app.titles("OPS") == ["Tōkyō 构建机"])
            #expect(app.titles("服务器 添加") == ["添加服务器"] && app.titles("没有这个").isEmpty && app.titles("  ").count == 7)
            app.workbench.close(panel)
            #expect(app.launcher.items(matching: "示例").map(\.action) == [.project(path: box.project.path, again: false)], "关闭后不再显示切换过去")
            // 从访达打开的文件夹不进最近项目，打开期间仍能找到。
            let other = box.root.appendingPathComponent("别处/b.md")
            try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# 乙\n".utf8).write(to: other)
            app.projects.openDocument(other)
            #expect(app.titles("别处") == ["别处", "别处"])
            // 移除最近项目。
            let item = try #require(app.launcher.items(matching: "示例").first)
            var proceed: (@MainActor () -> Void)?
            app.launcher.presentConfirmation = { alert, _, confirm in
                #expect(alert.buttons.map(\.title) == ["取消", "移除"])
                #expect(alert.buttons[1].hasDestructiveAction && alert.buttons[1].keyEquivalent.isEmpty)
                #expect(alert.informativeText.contains(box.project.path) && alert.informativeText.contains("最近文件"))
                proceed = confirm
            }
            let remove = try #require(app.launcher.commands(for: item).first { $0.title == "从列表移除" })
            #expect(remove.isDestructive)
            remove.perform()
            #expect(!app.titles("示例").isEmpty)
            let confirm = try #require(proceed)
            confirm()
            #expect(app.titles("示例").isEmpty)
            await app.workbench.shutdown()
        }
    }

    /// 普通终端就地变为项目后，立即视为已打开。
    @Test func convertedTerminalsCountAsOpen() async throws {
        try await withFixture { box in
            let app = App(box), id = app.workbench.open(.terminal(directory: box.project.path))
            app.projects.convertToProject(id)
            #expect(app.launcher.openProjects == [.init(path: box.project.path, panel: id)])
            app.launcher.perform(.project(path: box.project.path, again: false))
            #expect(app.workbench.focusedPanel == id && app.kinds.count == 2)
            await app.workbench.shutdown()
        }
    }

    @Test func openingPlacesReusesAndUsesNewTabs() async throws {
        try await withFixture { box in
            let app = App(box)
            app.workbench.window(app.workbench.layout.windows[0].id)?.setContentSize(NSSize(width: 1100, height: 700))
            app.launcher.perform(.terminal)
            #expect(app.tabs == 1 && app.kinds.count == 2, "默认宽度可容纳两列")
            app.launcher.perform(.accounts)
            let accounts = try #require(app.workbench.focusedPanel)
            app.launcher.perform(.terminal, inNewTab: true)
            let count = app.kinds.count, tabs = app.tabs
            app.launcher.perform(.accounts)
            app.launcher.perform(.accounts, inNewTab: true)
            #expect(app.kinds.count == count && app.tabs == tabs && app.workbench.focusedPanel == accounts, "账号总览只有一个")
            // 新标签页打开，空标签页则就地使用。
            app.launcher.perform(.project(path: box.project.path, again: false), inNewTab: true)
            #expect(app.tabs == tabs + 1)
            app.workbench.newTab(nil)
            app.launcher.perform(.project(path: box.project.path, again: true), inNewTab: true)
            #expect(app.tabs == tabs + 2 && app.workbench.layout.windows.count == 1)
            let first = app.launcher.openProjects[0].panel
            app.launcher.perform(.reveal(first))
            #expect(app.workbench.focusedPanel == first)
            try #require(app.launcher.commands(for: OpenItem(section: .accounts, symbol: "", title: "", action: .accounts)).first).perform()
            #expect(app.workbench.layout.windows.count == 2 && app.workbench.layout.windows[1].panels.map(\.id) == [accounts])
            await app.workbench.shutdown()
        }
    }

    /// 新增窗口后在其中选择内容，该窗口就地变为所选内容。
    @Test func blankPanelsTurnIntoTheChosenContent() async throws {
        try await withFixture { box in
            let app = App(box), controller = app.workbench!
            let window = try #require(controller.window(controller.layout.windows[0].id))
            window.setContentSize(NSSize(width: 1100, height: 700))
            controller.newPanel(nil)
            let blank = try #require(controller.focusedPanel)
            #expect(app.tabs == 1 && app.kinds == [.terminal(directory: app.kinds.first.flatMap { if case let .terminal(path) = $0 { path } else { nil } }), .blank])
            // 新窗口直接接收键盘。
            let host = try #require(window.firstResponder as? OpenListHost)
            host.doCommand(by: #selector(NSResponder.moveDown(_:)))
            host.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            #expect(controller.focusedPanel == blank && controller.content(blank) is TerminalPanel && app.kinds.count == 2)
            #expect(window.firstResponder !== host && host.superview == nil)
            // 选择已打开的项目时切换过去，不留下空白窗口。
            #expect(app.projects.open(box.project.path))
            let project = try #require(controller.focusedPanel), count = app.kinds.count
            controller.newPanel(nil)
            #expect(app.kinds.contains(.blank))
            app.launcher.perform(.reveal(project))
            #expect(controller.focusedPanel == project && !app.kinds.contains(.blank) && app.kinds.count == count)
            // 指定新标签页时不占用空白窗口。
            controller.newPanel(nil)
            app.launcher.perform(.terminal, inNewTab: true)
            #expect(app.kinds.contains(.blank) && app.kinds.count == count + 2)
            // 空标签页本身就是选择列表，不再新增窗口。
            controller.newTab(nil)
            let before = app.kinds.count
            #expect(!controller.validateMenuItem(NSMenuItem(title: "", action: #selector(WorkbenchController.newPanel(_:)), keyEquivalent: "")))
            controller.newPanel(nil)
            #expect(app.kinds.count == before)
            await controller.shutdown()
        }
    }

    @Test func serversAreAddedEditedDeletedAndConnected() async throws {
        try await withFixture { box in
            let app = App(box)
            @MainActor func save(_ original: SSHProfile?, _ change: @MainActor (SSHProfileDraft) -> Void) async throws -> SSHProfileDraft {
                var isFinished = false
                let draft = SSHProfileDraft(library: app.servers, original: original) { isFinished = true }
                draft.method = .agent
                change(draft)
                draft.save()
                try await wait { isFinished || draft.error != nil }
                return draft
            }
            let rejected = try await save(nil) { $0.host = "-oProxyCommand=x" }
            #expect(rejected.error != nil && app.servers.profiles.isEmpty)
            _ = try await save(nil) { $0.host = "192.0.2.1"; $0.name = "甲" }
            let profile = try #require(app.servers.profiles.first)
            #expect(app.titles("甲") == ["甲"])
            let snapshot = OpenListModel(launcher: app.launcher, isSearch: true)
            let old = try #require(snapshot.items.first { $0.action == .server(profile.id) })
            let originalCount = app.kinds.count
            _ = try await save(profile) { $0.name = "乙" }
            snapshot.open(old)
            #expect(app.kinds.count == originalCount && snapshot.problem?.contains("已变更") == true)
            #expect(app.titles("甲").isEmpty && app.titles("乙") == ["乙"] && app.servers.profiles.map(\.id) == [profile.id])
            let item = try #require(app.launcher.items(matching: "乙").first)
            #expect(app.launcher.commands(for: item).map(\.title) == ["连接", "编辑", "删除"])
            // 未连接的窗口在后台标签页中也会被复用，指定新标签页时另开。
            app.launcher.perform(item.action)
            let panel = try #require(app.workbench.focusedPanel)
            #expect(app.kinds.last == .ssh(profileID: profile.id))
            app.launcher.perform(item.action, inNewTab: true)
            #expect(app.kinds.count == 3 && app.workbench.focusedPanel != panel)
            try app.servers.delete(profile.id)
            #expect(app.titles("乙").isEmpty && app.kinds.count == 3, "已打开的窗口不受影响")
            app.launcher.perform(item.action)
            #expect(app.kinds.count == 3)
            await app.workbench.shutdown()
        }
    }

    @Test func searchEditorClearsWhenClosing() async throws {
        try await withFixture { box in
            let app = App(box), palette = SearchPalette(launcher: app.launcher)
            let panel = palette.make()
            let field = try #require(panel.initialFirstResponder as? NSTextField)
            try #require(panel.makeFirstResponder(field))
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.insertText("中文", replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(palette.model?.query == "中文")
            editor.setMarkedText("组字", selectedRange: NSRange(location: 0, length: 2),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(editor.hasMarkedText())
            palette.close()
            #expect(editor.string.isEmpty && editor.window == nil && editor.delegate == nil)
            let tabs = palette.make(tabsOnly: true)
            let second = try #require(tabs.initialFirstResponder as? NSTextField)
            try #require(tabs.makeFirstResponder(second))
            #expect(second.currentEditor() === editor && editor.string.isEmpty && !editor.hasMarkedText())
            #expect(editor.undoManager?.canUndo != true && palette.model?.query == "")
            palette.close()
            await app.workbench.shutdown()
        }
    }

    @Test func keyboardSelectsAndOpens() async throws {
        try await withFixture { box in
            let app = App(box), palette = SearchPalette(launcher: app.launcher)
            let panel = palette.make(), model = try #require(palette.model)
            let origin = try #require(app.workbench.focusedPanel)
            #expect(model.selected?.action == .reveal(origin))
            model.query = "账"
            #expect(model.selected?.title == "账号总览")
            model.query = "无此内容"
            #expect(model.selected == nil && model.handle(#selector(NSResponder.insertNewline(_:))) && palette.panel != nil, "没有结果时回车不动作")
            model.query = ""
            for _ in 0..<model.items.count { model.move(1) }
            #expect(model.selected?.action == .reveal(origin), "到末尾后回到开头")
            model.move(-1)
            #expect(model.selected?.title == "账号总览")
            model.query = "新建 终端"
            #expect(model.selected?.action == .terminal)
            let copy = try key("c"), find = try key("p"), enter = try key("\r"), close = try key("w")
            #expect(!panel.performKeyEquivalent(with: copy) && !panel.performKeyEquivalent(with: find) && palette.panel != nil)
            #expect(panel.performKeyEquivalent(with: enter) && palette.panel == nil)
            #expect(app.tabs == 2 && app.kinds.count == 2, "⌘回车在新标签页打开")
            let second = palette.make()
            #expect(second.performKeyEquivalent(with: close) && palette.panel == nil && app.kinds.count == 2, "⌘W 只关闭搜索")
            _ = palette.make()
            #expect(palette.model?.handle(#selector(NSResponder.cancelOperation(_:))) == true && palette.panel == nil)

            // 空标签页直接接收键盘。
            app.workbench.newTab(nil)
            let window = try #require(app.workbench.window(app.workbench.layout.windows[0].id))
            let host = try #require(window.firstResponder as? OpenListHost)
            #expect(host.accessibilityLabel() == "打开")
            #expect(host.accessibilityHelp()?.contains("方向键") == true && host.accessibilityRole() == .group)
            host.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            #expect(app.kinds.count == 2, "未选中时回车不动作")
            host.doCommand(by: #selector(NSResponder.moveDown(_:)))
            host.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            #expect(app.kinds.count == 3 && app.tabs == 3 && window.firstResponder !== host)
            await app.workbench.shutdown()
        }
    }

    @Test func shortcutsAreUniqueAndMatchThePlan() async throws {
        try await withFixture { box in
            NSApplication.shared.setActivationPolicy(.prohibited)
            let app = App(box), menu = MainMenu.make(workbench: app.workbench, projects: ProjectCommands(coordinator: app.projects))
            func all(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
            var keys: [String: String] = [:]
            for item in all(menu) where !item.keyEquivalent.isEmpty {
                let flags = item.keyEquivalentModifierMask, names: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
                let key = names.filter { flags.contains($0.0) }.map(\.1).joined() + item.keyEquivalent.uppercased()
                #expect(keys[key] == nil, "\(key)：\(keys[key] ?? "") 与 \(item.title)")
                keys[key] = item.title
            }
            let expected = ["⌘=": "放大终端字号", "⌘-": "缩小终端字号", "⌘0": "还原终端字号", "⌥⌘O": "在项目中查找文件", "⌘F": "查找", "⇧⌘F": "在项目中查找正文", "⌘O": "打开文件夹", "⌘T": "新建标签页", "⌥⌘N": "新建面板", "⌥⌘P": "回到上一个面板", "⇧⌘W": "关闭标签页", "⌘N": "新建终端", "⇧⌘N": "新建 macOS 窗口", "⌘P": "搜索并打开", "⌘1": "第 1 个标签页", "⌘9": "最后一个标签页",
                            "⌘[": "后退到上一位置", "⌘]": "前进到下一位置", "⌥⌘0": "返回上一区域", "⌥⌘1": "终端", "⌥⌘2": "文件", "⌥⌘3": "Git", "⌘D": "向右分屏", "⇧⌘D": "向下分屏", "⌘W": "关闭面板", "⇧⌘\r": "放大或还原", "⌥⌘\u{F702}": "焦点左移"]
            for (key, title) in expected { #expect(keys[key] == title, "\(key)") }

            for _ in 0..<3 { app.workbench.newTab(nil) }
            let tabs = app.workbench.layout.windows[0].tabs.map(\.id), items = all(menu).filter { $0.action == #selector(WorkbenchController.selectTab(_:)) }
            #expect(items.map { app.workbench.validateMenuItem($0) } == [true, true, true, true, false, false, false, false, true])
            app.workbench.selectTab(items[1])
            #expect(app.workbench.layout.windows[0].activeTab == tabs[1])
            app.workbench.selectTab(items[8])
            #expect(app.workbench.layout.windows[0].activeTab == tabs[3])
            await app.workbench.shutdown()
        }
    }

    /// 离屏排版。设置 WORKSPACE_RENDER_DIR 可导出图片检查。
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func listsLayOut(appearance: NSAppearance.Name) async throws {
        try await withFixture { box in
            let app = App(box)
            app.projects.open(box.project.path)
            for (name, host) in [("构建机", "build.example.com"), ("一个名字相当长的预发布服务器 staging-ap-northeast", "a-very-long-host-name.internal.example.com")] {
                try await app.servers.save(SSHProfile(name: name, host: host, authentication: .agent), password: nil)
            }
            app.workbench.newTab(nil)
            let window = try #require(app.workbench.window(app.workbench.layout.windows[0].id))
            let palette = SearchPalette(launcher: app.launcher), panel = palette.make()
            palette.model?.move(1)
            for (name, window) in [("empty-tab", window), ("palette", panel), ("new-window", window)] {
                if name == "new-window" {
                    app.workbench.activateTab(app.workbench.layout.windows[0].tabs[0].id)
                    app.workbench.newPanel(nil)
                }
                window.appearance = NSAppearance(named: appearance)
                let frame = try #require(window.contentView?.superview ?? window.contentView)
                for _ in 0..<4 { window.layoutIfNeeded(); frame.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(30)) }
                let image = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
                frame.cacheDisplay(in: frame.bounds, to: image)
                if let directory = ProcessInfo.processInfo.environment["WORKSPACE_RENDER_DIR"] {
                    let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(appearance == .aqua ? "light" : "dark").png")
                    try image.representation(using: .png, properties: [:])?.write(to: url)
                }
            }
            palette.close()
            await app.workbench.shutdown()
        }
    }
}

extension OpenList {
    @Test func connectionSurfacesKeepActionsAndDetailsSeparate() async throws {
        try await withFixture { box in
            let profile = SSHProfile(name: "临时构建服务器 · 华东测试区", host: "build.example", user: "sample", authentication: .agent)
            let app = App(box, offlineServer: profile)
            let panel = SSHPanel(profile: profile, environment: SSHEnvironment(helper: box.root, savedPassword: { _, _ in nil }))
            let draft = SSHProfileDraft(library: app.servers, original: nil) { Issue.record("无效端口不能保存") }
            draft.name = String(repeating: "华东预发布", count: 12)
            draft.host = "build.example"
            draft.port = "99999"
            draft.save()
            #expect(draft.error?.contains("65535") == true && !draft.isSaving)
            let form = NSHostingView(rootView: SSHProfileForm(draft: draft).dynamicTypeSize(.accessibility2)
                .background(Color(nsColor: .windowBackgroundColor)))
            for (root, size, file) in [(panel.view, NSSize(width: 420, height: 260), "disconnected"),
                                       (panel.view, NSSize(width: 150, height: 134), "compact"),
                                       (form as NSView, NSSize(width: 440, height: 420), "server")] {
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
                window.appearance = NSAppearance(named: .aqua)
                window.contentView = root
                try await Task.sleep(for: .milliseconds(80))
                root.layoutSubtreeIfNeeded()
                if root === panel.view {
                    #expect(panel.session.state == .disconnected && panel.session.terminal.state == .idle)
                    #expect(panel.session.terminal.view.isHidden && panel.title == profile.name)
                    #expect(!panel.focusView.isHiddenOrHasHiddenAncestor && panel.focusView.bounds.width > 32)
                    #expect(root.bounds.contains(root.convert(panel.focusView.bounds, from: panel.focusView)))
                    #expect(panel.status?.action?.title == "连接")
                }
                let rep = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
                root.cacheDisplay(in: root.bounds, to: rep)
                if let output = ProcessInfo.processInfo.environment["WORKSPACE_RENDER_DIR"] {
                    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output).appendingPathComponent(file + ".png"))
                }
                window.contentView = nil
            }
            panel.connect()
            await panel.close()
            await Task.yield()
            #expect(!panel.session.isActive && panel.session.terminal.state == .idle)
            await app.workbench.shutdown()
        }
    }
}
