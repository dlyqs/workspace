import AppKit
import WorkbenchKit

@MainActor
enum MainMenu {
    static func make(workbench: WorkbenchController, projects: ProjectCommands) -> NSMenu {
        let main = NSMenu()

        func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem()
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        /// 发给当前焦点所在的响应者。
        func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        func command(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = item(title, action, key, modifiers)
            item.target = workbench
            return item
        }
        func project(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = item(title, action, key, modifiers)
            item.target = projects
            return item
        }
        func find(_ title: String, _ action: NSFindPanelAction, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = item(title, #selector(NSTextView.performFindPanelAction(_:)), key, modifiers)
            item.tag = Int(action.rawValue)
            return item
        }
        func arrow(_ key: Int) -> String { String(UnicodeScalar(UInt32(key))!) }

        _ = add("Workspace", [
            item("关于 Workspace", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("隐藏 Workspace", #selector(NSApplication.hide(_:)), "h"),
            item("隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            .separator(),
            item("退出 Workspace", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = add("文件", [
            command("新建终端", #selector(WorkbenchController.newTerminal(_:)), "t"),
            command("新建窗口", #selector(WorkbenchController.newWindow(_:)), "n"),
            project("打开文件夹", #selector(ProjectCommands.openFolder(_:)), "o"),
            .separator(),
            command("移到新窗口", #selector(WorkbenchController.detachPanel(_:)), "n", [.command, .shift]),
            command("关闭面板", #selector(WorkbenchController.closePanel(_:)), "w"),
            item("关闭窗口", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
        ])
        _ = add("编辑", [
            item("撤销", Selector(("undo:")), "z"),
            item("重做", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("剪切", #selector(NSText.cut(_:)), "x"),
            item("拷贝", #selector(NSText.copy(_:)), "c"),
            item("粘贴", #selector(NSText.paste(_:)), "v"),
            item("全选", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            find("查找", .showFindPanel, "f"),
            find("查找下一个", .next, "g"),
            find("查找上一个", .previous, "g", [.command, .shift]),
        ])
        _ = add("显示", [
            command("切换侧栏", #selector(WorkbenchController.toggleSidebar(_:)), "s", [.command, .control]),
            project("工作台侧栏", #selector(ProjectCommands.showWorkbench(_:)), "1"),
            project("项目侧栏", #selector(ProjectCommands.showProject(_:)), "2"),
            project("提交侧栏", #selector(ProjectCommands.showCommit(_:)), "3"),
            project("定位当前文件", #selector(ProjectCommands.locateFile(_:)), "j", [.command, .shift]),
            project("切换 Markdown 阅读、源码与并排", #selector(ProjectCommands.cycleMarkdown(_:)), "m", [.command, .shift]),
            .separator(),
            command("向右分屏", #selector(WorkbenchController.splitRight(_:)), "d"),
            command("向下分屏", #selector(WorkbenchController.splitDown(_:)), "d", [.command, .shift]),
            command("向左分屏", #selector(WorkbenchController.splitLeft(_:))),
            command("向上分屏", #selector(WorkbenchController.splitUp(_:))),
            .separator(),
            command("放大或还原面板", #selector(WorkbenchController.toggleZoom(_:)), "\r", [.command, .shift]),
            command("恢复均等比例", #selector(WorkbenchController.equalizePanels(_:)), "=", [.command, .control]),
            .separator(),
            command("焦点左移", #selector(WorkbenchController.focusLeft(_:)), arrow(NSLeftArrowFunctionKey), [.command, .option]),
            command("焦点右移", #selector(WorkbenchController.focusRight(_:)), arrow(NSRightArrowFunctionKey), [.command, .option]),
            command("焦点上移", #selector(WorkbenchController.focusUp(_:)), arrow(NSUpArrowFunctionKey), [.command, .option]),
            command("焦点下移", #selector(WorkbenchController.focusDown(_:)), arrow(NSDownArrowFunctionKey), [.command, .option]),
        ])
        _ = add("Git", [
            project("日志", #selector(ProjectCommands.showLog(_:)), "9"),
            .separator(),
            project("提交", #selector(ProjectCommands.showCommit(_:)), "k"),
            project("获取", #selector(ProjectCommands.fetch(_:))),
            project("拉取", #selector(ProjectCommands.pull(_:)), "p", [.command, .shift]),
            project("推送", #selector(ProjectCommands.push(_:)), "k", [.command, .shift]),
            .separator(),
            project("新建分支", #selector(ProjectCommands.newBranch(_:))),
            .separator(),
            project("刷新", #selector(ProjectCommands.refresh(_:)), "r"),
        ])
        NSApp.windowsMenu = add("窗口", [
            item("最小化", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("缩放", #selector(NSWindow.performZoom(_:))),
        ])
        return main
    }
}
