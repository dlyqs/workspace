import AppKit
import Darwin
@testable import ProjectKit
import Testing
@testable import WorkspaceApp
import WorkspaceCore

extension ProjectWindows {
    /// 与旧版使用同一项目和菜单命令。在计时外验证进程、可见区域和实际响应者。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKSPACE_PANEL_BENCH"] == "1"))
    func projectSwitchBenchmark() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            try box.write("a.swift", "let count = 1\n")
            try await box.commit("示例")
            try box.write("a.swift", "let count = 2\n")
            let session = try await box.session()
            let (desk, projects) = make(box)
            let commands = ProjectCommands(coordinator: projects)
            let id = desk.open(.project(ProjectPane(path: session.path)))
            let panel = try #require(desk.content(id) as? ProjectPanel)
            let before = try #require(pid(panel))
            let terminal = try #require(panel.terminal)
            let window = try #require(panel.view.window)
            window.setContentSize(NSSize(width: 1100, height: 700))
            terminal.session.send("echo ready$((6*7)); sleep 300\n")
            try await wait { terminal.session.text.contains("ready42") && terminal.session.foregroundProgram == "sleep" }
            panel.model.showFile(session.path + "/a.swift")
            await panel.model.viewer?.finishLoading()
            commands.showTerminal(nil)
            window.layoutIfNeeded()
            try #require(window.makeFirstResponder(terminal.view))

            @MainActor func measure(_ name: String) async throws {
                var times = [Double](), misses = 0
                for index in 0..<103 {
                    let target: ProjectView = [.files, .git, .terminal][index % 3]
                    let start = ContinuousClock.now
                    switch target {
                    case .terminal: commands.showTerminal(nil)
                    case .files: commands.showFiles(nil)
                    case .git: commands.showGit(nil)
                    }
                    window.layoutIfNeeded()
                    let responder = window.firstResponder as? NSView
                    let correct = panel.model.view == target && responder?.isDescendant(of: panel.focusView) == true
                        && responder?.isHiddenOrHasHiddenAncestor == false && panel.focusView.bounds.width > 0
                    times.append((ContinuousClock.now - start) / .milliseconds(1))
                    if !correct { misses += 1 }
                    try await Task.sleep(for: .milliseconds(10))
                }
                let hot = times.dropFirst(3).sorted()
                print(String(format: "%@ 首轮三次 %.3f / %.3f / %.3f，热态 n=100 P50 %.3f / P95 %.3f / 最长 %.3f ms，响应者不符 %d",
                             name, times[0], times[1], times[2], hot[49], hot[94], hot[99], misses))
                #expect(pid(panel) == before)
                #expect(hot[94] <= 50)
                #if !WORKSPACE_BASELINE
                #expect(misses == 0)
                #endif
            }

            try await measure("单视图")
            #if !WORKSPACE_BASELINE
            panel.model.arrange(.comparisonTerminal)
            window.layoutIfNeeded()
            try #require(panel.container.visible.count == 3)
            try await measure("三处同显")
            #endif
            await desk.shutdown()
        }
    }
}

extension ProjectWindows {
    /// 内存回落与对象释放分开检查。保留一个项目面板，反复在同一会话中交替查路径和正文。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKSPACE_PANEL_BENCH"] == "1"))
    func searchLifetimeBenchmark() async throws {
        try await withFixture { box in
            for index in 0..<100 {
                try box.write("src/示例\(index).txt", "测试命中\n" + String(repeating: "sample\n", count: 1500))
            }
            let (desk, projects) = make(box)
            let palette = FilePalette(projects: projects)
            let id = desk.open(.project(ProjectPane(path: box.project.path, view: .files)))
            let panel = try #require(desk.content(id) as? ProjectPanel)
            let window = try #require(panel.view.window)
            window.layoutIfNeeded()
            let session = panel.model.session
            try await wait { session.isLoaded }
            let models = NSHashTable<AnyObject>.weakObjects()
            let panels = NSHashTable<NSPanel>.weakObjects()
            let inputs = NSHashTable<NSTextField>.weakObjects()
            weak var firstEditor: NSText?
            var peak = Self.memory()

            @MainActor func cycle(_ index: Int) async throws {
                let text = index.isMultiple(of: 2)
                let popup = try #require(palette.make(id, text: text))
                panels.add(popup)
                popup.layoutIfNeeded()
                let input = try #require(popup.initialFirstResponder as? NSTextField)
                inputs.add(input)
                try #require(popup.makeFirstResponder(input))
                let editor = try #require(input.currentEditor())
                if index == 1 { firstEditor = editor }
                #expect(firstEditor === editor)
                #expect(editor.string.isEmpty)
                if text {
                    let model = try #require(palette.textSearch)
                    models.add(model)
                    model.query.term = "测试命中"
                    try await wait { !model.searching }
                    try #require(model.results.count == 100)
                } else {
                    let model = try #require(palette.model)
                    models.add(model)
                    model.query = "示例99"
                    try await wait { !model.searching && model.selected != nil }
                    try #require(model.selected?.path == "src/示例99.txt")
                }
                popup.layoutIfNeeded()
                peak = max(peak, Self.memory())
                palette.close()
                #expect(editor.window == nil && editor.string.isEmpty)
                #expect(palette.panel == nil && palette.textSearch == nil && palette.model == nil)
            }

            for index in 1...120 {
                try await cycle(index)
                if index.isMultiple(of: 20) {
                    try await Task.sleep(for: .milliseconds(250))
                    var stats = malloc_statistics_t()
                    malloc_zone_statistics(nil, &stats)
                    print(String(format: "关闭 %d 次  物理内存 %.1f MiB，堆在用 %.1f MiB，存活模型 %d，浮层 %d，输入框 %d", index,
                                 Self.memory(), Double(stats.size_in_use) / 1_048_576, models.allObjects.count,
                                 panels.allObjects.count, inputs.allObjects.count))
                }
            }
            await desk.shutdown()
            try await Task.sleep(for: .seconds(1))
            print(String(format: "采样峰值 %.1f MiB，关闭项目后 %.1f MiB", peak, Self.memory()))
            #expect(session.fileIndex.listing.entries.isEmpty)
            #expect(models.allObjects.isEmpty && panels.allObjects.isEmpty && inputs.allObjects.isEmpty)
        }
    }
}
