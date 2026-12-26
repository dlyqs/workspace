import AccountsKit
import AppKit
import Darwin
import ProjectKit
import SwiftUI
import TerminalKit
import WorkbenchKit
import WorkspaceCore

private func reportTiming(_ name: String, _ samples: [Double]) {
    guard let first = samples.first, let longest = samples.max() else { return }
    print(String(format: "\(name) n=%d 首次 %.2f / P50 %.2f / P95 %.2f / 最长 %.2f ms",
                 samples.count, first, percentile(samples, 0.5), percentile(samples, 0.95), longest))
}

/// 只用于占位的面板，内容由调用方给出。
@MainActor private final class BenchPanel: PanelContent {
    let view: NSView
    let title = "基准"
    let restorableKind: PanelDescriptor.Kind
    var onChange: (() -> Void)?
    private let onClose: () async -> Void

    init(_ kind: PanelDescriptor.Kind, _ view: NSView, onClose: @escaping () async -> Void = {}) {
        restorableKind = kind
        self.view = view
        self.onClose = onClose
    }
    func close() async { await onClose() }
}

/// 合成账号，不访问网络，也不读取任何登录态。
private struct BenchProvider: AccountProvider {
    let service: AccountService
    var directoryName: String { "bench" }
    func reading() -> AccountReading {
        let id = UUID().uuidString, now = Date()
        let windows = [QuotaWindow.Period.fiveHours, .week].map {
            QuotaWindow(poolID: "main", poolName: nil, period: $0, usedPercent: 40, resetsAt: now.addingTimeInterval(7200))
        }
        return AccountReading(userID: id, workspaceID: nil, email: "\(id.prefix(6))@example.com",
                              snapshot: QuotaSnapshot(plan: "Pro", windows: windows, sharedPoolID: "main", sampledAt: now))
    }
    func signIn(home: URL, openURL: @escaping @Sendable (URL) async -> Void) async throws -> AccountReading { reading() }
    func refresh(home: URL) async throws -> AccountReading { reading() }
    func signOut(home: URL) async throws {}
    func failure(for error: any Error) -> AccountFailure { .unreadable }
}

/// 每秒 256 KiB 的带序号混合输出，由基准程序自身作为子进程运行。
func emitSequence(_ name: String, seconds: Int) {
    let start = ContinuousClock.now
    var line = 0
    for tick in 0..<(seconds * 64) {
        var block = ""
        while block.utf8.count < 4096 {
            block += "\u{1b}[3\(line % 8)m<\(name):\(line)>\u{1b}[0m 混合输出 mixed ANSI 中文宽字符 0123456789\r\n"
            line += 1
        }
        FileHandle.standardOutput.write(Data(block.utf8))
        let next = start + .milliseconds((tick + 1) * 1000 / 64)
        let wait = next - ContinuousClock.now
        if wait > .zero { usleep(UInt32(wait / .microseconds(1))) }
    }
    print("<\(name):结束:\(line)>")
}

private func openDescriptors() -> Int { (0..<Int32(getdtablesize())).count { fcntl($0, F_GETFD) != -1 } }

private func childProcesses() -> Int {
    var pids = [pid_t](repeating: 0, count: 512)
    let count = proc_listchildpids(getpid(), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    return max(0, Int(count))
}

@MainActor private final class BenchWorkbench {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-mixed-\(getpid())")
    let library: ProjectLibrary
    let accounts: AccountsModel
    var terminals: [String: TerminalSession] = [:]
    private(set) var workbench: WorkbenchController!

    init(_ build: (inout WorkspaceLayout, String) -> Void, prepare: (URL) async throws -> Void) async throws {
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try await prepare(project)
        let paths = AppPaths(root: root.appendingPathComponent("support"))
        library = ProjectLibrary(paths: paths)
        let services = AccountService.allCases
        accounts = AccountsModel(store: AccountStore(paths: paths, providers: services.map(BenchProvider.init)), services: services) { _ in }
        for service in services { for _ in 0..<3 { _ = try await accounts.store.add(service) { _ in } } }
        var layout = WorkspaceLayout()
        build(&layout, project.path)
        let store = LayoutStore(paths: paths)
        try store.save(layout)
        workbench = WorkbenchController(store: store, showsWindows: false, makeContent: { [unowned self] in make($0.kind) })
        workbench.restore()
    }

    private func make(_ kind: PanelDescriptor.Kind) -> any PanelContent {
        switch kind {
        case let .terminal(name):
            let session = TerminalSession()
            terminals[name ?? ""] = session
            return BenchPanel(kind, session.view) { await session.close() }
        case let .project(pane) where pane.view == .git:
            let model = GitLogModel(session: library.open(pane.path)!)
            return BenchPanel(kind, NSHostingView(rootView: GitLogView(model: model))) { model.close() }
        case let .project(pane):
            let model = FileViewerModel(session: library.open(pane.path)!, path: pane.file!)
            return BenchPanel(kind, NSHostingView(rootView: FileView(model: model))) { model.close() }
        default: return BenchPanel(kind, NSHostingView(rootView: AccountsView(model: accounts)))
        }
    }

    var contents: [NSView] { workbench.layout.windows.compactMap { workbench.window($0.id)?.contentView } }

    /// 面板内最高的滚动区域。
    var scrollViews: [(String, NSScrollView)] {
        func all(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return workbench.layout.panels.filter { ["Git 日志", "Markdown"].contains(label($0.kind)) }.compactMap(best)
        func best(_ panel: PanelDescriptor) -> (String, NSScrollView)? {
            all(workbench.content(panel.id)!.view).filter { !$0.isHiddenOrHasHiddenAncestor }
                .max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }.map { (label(panel.kind), $0) }
        }
    }

    func finish() async {
        await workbench.shutdown()
        try? FileManager.default.removeItem(at: root)
    }
}

private func label(_ kind: PanelDescriptor.Kind) -> String {
    switch kind {
    case .terminal: "终端"
    case let .project(pane): pane.view == .git ? "Git 日志" : "Markdown"
    default: "账号"
    }
}

/// 1 MiB Markdown 与两千个提交的仓库。
private func prepareProject(_ project: URL) throws {
    try Data(markdownSample(bytes: 1 << 20).utf8).write(to: project.appendingPathComponent("a.md"))
    var stream = ""
    for index in 0..<2000 {
        stream += "commit refs/heads/main\ncommitter A <a@x> \(1_700_000_000 + index * 60) +0000\ndata 6\n提交\nM 100644 inline f\(index % 50).txt\ndata 2\nx\n\n"
    }
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.currentDirectoryURL = project
    git.arguments = ["init", "-q", "-b", "main"]
    try git.run(); git.waitUntilExit()
    let load = Process(), input = Pipe()
    load.executableURL = git.executableURL
    load.currentDirectoryURL = project
    load.arguments = ["fast-import", "--quiet"]
    load.standardInput = input
    try load.run()
    input.fileHandleForWriting.write(Data(stream.utf8))
    try input.fileHandleForWriting.close()
    load.waitUntilExit()
}

/// 两个窗口、四个终端、Git、Markdown 与 12 个账号。用法：WorkspaceBench mixed [输出秒数，默认 60]
@MainActor func runMixedBench(seconds: Int) async throws {
    let bench = try await BenchWorkbench({ layout, project in
        func panel(_ kind: PanelDescriptor.Kind) -> PanelDescriptor { PanelDescriptor(kind: kind) }
        let a = panel(.terminal(directory: "A")), b = panel(.terminal(directory: "B")), c = panel(.terminal(directory: "C"))
        layout.openWindow(a)
        layout.insert(panel(.project(ProjectPane(path: project, view: .git, section: .log))), at: .right, of: a.id)
        layout.insert(b, at: .bottom, of: a.id)
        layout.openWindow(c)
        layout.insert(panel(.project(ProjectPane(path: project, view: .files, file: project + "/a.md"))), at: .right, of: c.id)
        layout.insert(panel(.terminal(directory: "D")), at: .bottom, of: c.id)
        layout.insert(panel(.accounts), at: .bottom, of: c.id)
    }, prepare: prepareProject)
    let own = Bundle.main.executablePath!, names = ["A", "B", "C", "D"]
    for name in names {
        // 输出命令只进入夹具的临时 shell，避免保存到用户的历史记录。
        var shell = LaunchSpec.loginShell(directory: bench.root.path)
        shell.environment["HOME"] = bench.root.path
        shell.environment["ZDOTDIR"] = bench.root.path
        bench.terminals[name]!.launch(shell)
    }
    try await Task.sleep(for: .seconds(4))
    bench.contents.forEach(draw)
    try await Task.sleep(for: .seconds(1))
    print("窗口 \(bench.contents.count)，终端 \(names.count)，账号 \(bench.accounts.sections.flatMap(\.rows).count)")
    print(String(format: "稳态物理内存 %.1f MiB", footprintMiB()))

    // 拖动窗口边缘时，每帧重排全部面板。绘制在这里走 CPU 位图，屏幕上由系统分层合成，因此分开计时。
    var layouts: [Double] = [], frames: [Double] = [], panels: [String: [Double]] = [:]
    for index in 0..<240 {
        for id in bench.workbench.layout.windows.map(\.id) {
            guard let window = bench.workbench.window(id), let content = window.contentView else { continue }
            let start = ContinuousClock.now
            window.setContentSize(NSSize(width: 1100 + CGFloat(index % 60) * 4, height: 700 + CGFloat(index % 60)))
            content.layoutSubtreeIfNeeded()
            layouts.append(milliseconds(since: start))
            for panel in bench.workbench.layout.window(id)!.active.panels {
                let start = ContinuousClock.now
                draw(bench.workbench.content(panel.id)!.view)
                panels[label(panel.kind), default: []].append(milliseconds(since: start))
            }
            frames.append(milliseconds(since: start))
        }
        try await Task.sleep(for: .milliseconds(4))
    }
    reportTiming("重排", layouts)
    reportTiming("重排与绘制", frames)
    print(String(format: "调整窗口尺寸　重排 中位数 %.1f / P95 %.1f / 最长 %.1f ms，连同位图绘制 P95 %.1f ms",
                 percentile(layouts, 0.5), percentile(layouts, 0.95), layouts.max()!, percentile(frames, 0.95)))
    for (name, samples) in panels.sorted(by: { $0.key < $1.key }) { print(String(format: "  \(name) 绘制 P95 %.1f ms", percentile(samples, 0.95))) }

    // 滚动 Git 日志与 Markdown，每帧移动约三行并重绘。
    for (name, view) in bench.scrollViews {
        var samples: [Double] = []
        for index in 0..<240 {
            let start = ContinuousClock.now
            view.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(index) * 54))
            view.reflectScrolledClipView(view.contentView)
            draw(view)
            samples.append(milliseconds(since: start))
            try await Task.sleep(for: .milliseconds(2))
        }
        reportTiming("滚动 \(name)", samples)
        print(String(format: "滚动 \(name)　P95 %.1f / 最长 %.1f ms", percentile(samples, 0.95), samples.max()!))
    }

    // 四路输出，另用一个终端测回显。
    for name in names { bench.terminals[name]!.send("exec '\(own)' emit \(name) \(seconds)\n") }
    let echo = TerminalSession()
    echo.launch(LaunchSpec(executable: "/bin/cat"))
    var gaps: [Double] = [], echoes: [Double] = [], draws: [Double] = [], last = ContinuousClock.now, peak = 0.0
    let cpu = cpuSeconds(), begin = ContinuousClock.now
    var tick = 0
    while names.contains(where: { bench.terminals[$0]!.isRunning }), ContinuousClock.now - begin < .seconds(seconds + 20) {
        let marker = "e\(tick)x", start = ContinuousClock.now
        echo.send(marker)
        while !echo.text.contains(marker) {
            try await Task.sleep(for: .microseconds(300))
            gaps.append(milliseconds(since: last)); last = .now
        }
        echoes.append(milliseconds(since: start))
        echo.send("\n")
        if tick % 10 == 0 {
            let start = ContinuousClock.now
            draw(bench.terminals[names[tick / 10 % 4]]!.view)
            draws.append(milliseconds(since: start))
            peak = max(peak, footprintMiB())
        }
        tick += 1
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(2))
            gaps.append(milliseconds(since: last)); last = .now
        }
    }
    let elapsed = milliseconds(since: begin) / 1000
    reportTiming("回显到缓冲区", echoes)
    reportTiming("主线程间隔", gaps)
    print(String(format: "四路输出 %.0f 秒　回显到缓冲区 P95 %.1f ms，单终端绘制 P95 %.1f ms，主线程间隔 P95 %.1f / 最长 %.1f ms，CPU %.0f%%，峰值内存 %.1f MiB",
                 elapsed, percentile(echoes, 0.95), percentile(draws, 0.95), percentile(gaps, 0.95), gaps.max()!, (cpuSeconds() - cpu) / elapsed * 100, peak))
    for name in names { print("输出 \(name)：\(checkSequence(bench.terminals[name]!.text, name))") }
    await echo.close()

    try await Task.sleep(for: .seconds(5))
    print(String(format: "四个终端回滚已满后的稳态内存 %.1f MiB", footprintMiB()))

    // 反复开关终端面板，检查描述符、进程与内存。
    func cycle(_ count: Int) async throws {
        for _ in 0..<count {
            let id = bench.workbench.open(.terminal(directory: "临时"))
            let session = bench.terminals["临时"]!
            session.launch(.loginShell(directory: nil))
            try await Task.sleep(for: .milliseconds(20))
            bench.workbench.close(id)
            await session.close()
        }
        bench.terminals["临时"] = nil
        try await Task.sleep(for: .seconds(6))
    }
    try await cycle(20)
    let memory = footprintMiB(), descriptors = openDescriptors(), children = childProcesses()
    try await cycle(100)
    print(String(format: "预热后开关 100 次　内存 %.1f → %.1f MiB（%+.1f%%），描述符 %d → %d，子进程 %d → %d",
                 memory, footprintMiB(), (footprintMiB() / memory - 1) * 100, descriptors, openDescriptors(), children, childProcesses()))
    await bench.finish()
    print("退出后子进程 \(childProcesses())")
}

/// 三个标签页：终端与 Git 日志、终端与 1 MiB Markdown、终端与 12 个账号。用法：WorkspaceBench tabs
@MainActor func runTabsBench() async throws {
    let bench = try await BenchWorkbench({ layout, project in
        func panel(_ kind: PanelDescriptor.Kind) -> PanelDescriptor { PanelDescriptor(kind: kind) }
        let a = panel(.terminal(directory: "A")), b = panel(.terminal(directory: "B")), c = panel(.terminal(directory: "C"))
        let window = layout.openWindow(a)
        layout.insert(panel(.project(ProjectPane(path: project, view: .git, section: .log))), at: .right, of: a.id)
        layout.addTab(b, in: window)
        layout.insert(panel(.project(ProjectPane(path: project, view: .files, file: project + "/a.md"))), at: .right, of: b.id)
        layout.addTab(c, in: window)
        layout.insert(panel(.accounts), at: .right, of: c.id)
    }, prepare: prepareProject)
    let window = bench.workbench.layout.windows[0], content = bench.workbench.window(window.id)!.contentView!
    // 首次显示时创建内容，单独计时。
    var first: [Double] = []
    for tab in window.tabs {
        let start = ContinuousClock.now
        bench.workbench.activateTab(tab.id)
        content.layoutSubtreeIfNeeded()
        draw(content)
        first.append(milliseconds(since: start))
    }
    for session in bench.terminals.values { session.launch(.loginShell(directory: nil)) }
    try await Task.sleep(for: .seconds(4))
    var switches: [Double] = [], frames: [Double] = []
    for index in 0..<300 {
        let start = ContinuousClock.now
        bench.workbench.activateTab(window.tabs[index % 3].id)
        content.layoutSubtreeIfNeeded()
        switches.append(milliseconds(since: start))
        draw(content)
        frames.append(milliseconds(since: start))
        try await Task.sleep(for: .milliseconds(10))
    }
    reportTiming("各标签首次显示", first)
    reportTiming("热切换与排版", switches)
    reportTiming("热切换含位图", frames)
    print(String(format: "切换标签页 300 次　切换与排版 P95 %.1f ms，连同整窗位图绘制 中位数 %.1f / P95 %.1f / 最长 %.1f ms；首次显示最长 %.1f ms",
                 percentile(switches, 0.95), percentile(frames, 0.5), percentile(frames, 0.95), frames.max()!, first.max()!))
    await bench.finish()
}

/// 核对回滚区内的序号连续、无串窗，且最后一行已到达。
private func checkSequence(_ text: String, _ name: String) -> String {
    var previous: Int?, count = 0, problems = 0, end: Int?
    for line in text.split(separator: "\n") {
        guard let open = line.firstIndex(of: "<"), let close = line[open...].firstIndex(of: ">") else { continue }
        let parts = line[line.index(after: open)..<close].split(separator: ":")
        guard parts.count >= 2 else { continue }
        if parts[0] != name { problems += 1; continue }
        if parts[1] == "结束" { end = parts.last.flatMap { Int($0) }; continue }
        guard let number = Int(parts[1]) else { continue }
        if let previous, number != previous + 1 { problems += 1 }
        previous = number
        count += 1
    }
    let isComplete = end != nil && previous.map { $0 + 1 } == end
    return "共 \(end ?? 0) 行，核对末尾 \(count) 行，\(problems == 0 && isComplete ? "连续完整" : "有 \(problems) 处异常，完整：\(isComplete)")"
}

/// 两个空闲终端与账号总览。用法：WorkspaceBench idle [秒数，默认 300]
@MainActor func runIdleBench(seconds: Int) async throws {
    let bench = try await BenchWorkbench({ layout, _ in
        let a = PanelDescriptor(kind: .terminal(directory: "A"))
        layout.openWindow(a)
        layout.insert(PanelDescriptor(kind: .terminal(directory: "B")), at: .bottom, of: a.id)
        layout.insert(PanelDescriptor(kind: .accounts), at: .right, of: a.id)
    }, prepare: { _ in })
    for session in bench.terminals.values { session.launch(.loginShell(directory: nil)) }
    bench.accounts.setVisible(true, panel: bench.workbench)
    try await Task.sleep(for: .seconds(4))
    bench.contents.forEach(draw)
    try await Task.sleep(for: .seconds(2))
    let cpu = cpuSeconds()
    try await Task.sleep(for: .seconds(seconds))
    print(String(format: "空闲 %d 秒　CPU 单核 %.3f%%，物理内存 %.1f MiB", seconds, (cpuSeconds() - cpu) / Double(seconds) * 100, footprintMiB()))
    bench.accounts.setVisible(false, panel: bench.workbench)
    await bench.finish()
}

/// 重复启动自身，测到首个登录 shell 给出输出为止。窗口只在内存中创建。用法：WorkspaceBench startup
func runStartupBench() throws {
    var samples: [Double] = []
    for _ in 0..<31 {
        let child = Process(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: Bundle.main.executablePath!)
        child.arguments = ["startup-child"]
        child.standardOutput = output
        let start = ContinuousClock.now
        try child.run()
        _ = output.fileHandleForReading.availableData
        samples.append(milliseconds(since: start))
        child.waitUntilExit()
    }
    reportTiming("热启动", Array(samples.dropFirst()))
    print(String(format: "启动到终端可输入　首次 %.0f ms，其后 30 次中位数 %.0f / P95 %.0f ms", samples[0],
                 percentile(Array(samples.dropFirst()), 0.5), percentile(Array(samples.dropFirst()), 0.95)))
}

@MainActor func runStartupChild() async throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-startup-\(getpid())")
    defer { try? FileManager.default.removeItem(at: root) }
    var panel: TerminalPanel?
    let workbench = WorkbenchController(store: LayoutStore(url: root.appendingPathComponent("layout-v2.json")), showsWindows: false,
                                        makeContent: { _ in let made = TerminalPanel(directory: nil); panel = made; return made })
    var isReady = false
    workbench.restore()
    panel!.session.onNextOutput { isReady = true }
    while !isReady { try await Task.sleep(for: .milliseconds(1)) }
    print("ready")
    fflush(stdout)
    await workbench.shutdown()
}
