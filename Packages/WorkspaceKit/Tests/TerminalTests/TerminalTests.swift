import AppKit
import Darwin
import Testing
@testable import TerminalKit

@MainActor
private func wait(_ limit: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + limit
    while !condition() {
        if ContinuousClock.now > deadline { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

private func openDescriptors() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1 }

@MainActor private func shell(_ script: String) -> LaunchSpec {
    LaunchSpec(executable: "/bin/sh", arguments: ["-c", script])
}

/// 使用不附着窗口的真实终端视图和 PTY，不显示界面。
@Suite(.serialized) @MainActor struct TerminalSessions {
    @Test func interleavedSessionsKeepTheirOwnBytes() async {
        let a = TerminalSession(), b = TerminalSession()
        #expect(a.launch(LaunchSpec(executable: "/bin/cat")) && b.launch(LaunchSpec(executable: "/bin/cat")))
        for index in 0..<40 {
            a.send("alpha-\(index)\n")
            b.send("beta-\(index)-中文\n")
        }
        #expect(await wait { a.text.contains("alpha-39\nalpha-39") || a.text.components(separatedBy: "alpha-39").count > 2 })
        #expect(await wait { b.text.components(separatedBy: "beta-39-中文").count > 2 })
        #expect(!a.text.contains("beta") && !b.text.contains("alpha"))
        await a.close()
        #expect(b.isRunning)
        b.send("still-here\n")
        #expect(await wait { b.text.contains("still-here") })
        await b.close()
    }

    /// 用户可以在收到退出通知后立刻重新打开。旧的异步回收还在等待，不应结束新进程。
    @Test(arguments: [true, false]) func closingOneSessionNeverStopsItsReplacement(sameView: Bool) async throws {
        let session = TerminalSession()
        let replacement = sameView ? session : TerminalSession()
        try #require(session.launch(LaunchSpec(executable: "/bin/cat")))
        session.send("first\n")
        try #require(await wait { session.text.contains("first") })
        var newPID: pid_t?
        session.onStateChange = { [weak session] state in
            guard case .exited = state, let session else { return }
            session.onStateChange = nil
            if replacement.launch(LaunchSpec(executable: "/bin/cat")), case let .running(pid) = replacement.state {
                newPID = pid
            }
        }
        await session.close()
        let expected = try #require(newPID)
        #expect(replacement.state == .running(pid: expected))
        if replacement.isRunning {
            replacement.send("replacement\n")
            #expect(await wait { replacement.text.contains("replacement") })
        }
        await replacement.close()
    }

    @Test func resizeReachesTheProgram() async {
        let session = TerminalSession()
        session.launch(shell("trap 'stty size' WINCH; echo ready; while :; do sleep 0.05; done"))
        #expect(await wait { session.text.contains("ready") })
        session.view.setFrameSize(NSSize(width: 900, height: 500))
        let expected = session.view.terminalDimensions
        #expect(await wait { session.text.contains("\(expected.rows) \(expected.cols)") })
        await session.close()
    }

    @Test func interruptAndExitCodeAreReported() async {
        let session = TerminalSession()
        session.launch(shell("trap 'exit 42' INT; echo ready; while :; do sleep 0.05; done"))
        #expect(await wait { session.text.contains("ready") })
        session.send("\u{03}")
        #expect(await wait { session.state == .exited(code: 42) })
        // 同一视图可再次启动并保留历史。
        #expect(session.launch(shell("echo again")))
        #expect(await wait { session.state == .exited(code: 0) && session.text.contains("again") })
        #expect(session.text.contains("ready"))
    }

    @Test func loginShellReportsDirectoryAndForegroundProgram() async {
        let session = TerminalSession()
        session.launch(.loginShell(directory: "/usr/share"))
        #expect(session.isRunning)
        #expect(await wait { session.workingDirectory == "/usr/share" })
        #expect(await wait(.seconds(15)) { !session.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        session.send("sleep 60\n")
        #expect(await wait(.seconds(15)) { session.foregroundProgram == "sleep" })
        await session.close()
        #expect(!session.isRunning)
    }

    @Test func closeRemovesBackgroundAndStubbornProcesses() async throws {
        let session = TerminalSession()
        session.launch(shell("trap '' HUP TERM; (trap '' HUP; sleep 300) & echo pid=$!; while :; do sleep 1; done"))
        #expect(await wait { session.text.contains("pid=") })
        try await Task.sleep(for: .milliseconds(50))
        let digits = session.text.components(separatedBy: "pid=")[1].prefix { $0.isNumber }
        let background = try #require(pid_t(digits))
        #expect(kill(background, 0) == 0)
        await session.close()
        #expect(!session.isRunning)
        #expect(await wait { kill(background, 0) == -1 })
    }

    @Test func hundredCyclesLeaveNoDescriptorsOrProcesses() async {
        let warm = TerminalSession()
        warm.launch(LaunchSpec(executable: "/bin/cat"))
        await warm.close()
        try? await Task.sleep(for: .milliseconds(100))
        let before = openDescriptors()
        var pids: [pid_t] = []
        for _ in 0..<100 {
            let session = TerminalSession()
            session.launch(LaunchSpec(executable: "/bin/cat"))
            if case let .running(pid) = session.state { pids.append(pid) }
            await session.close()
        }
        #expect(pids.count == 100)
        #expect(await wait { openDescriptors() <= before + 2 })
        #expect(pids.allSatisfy { kill($0, 0) == -1 })
    }

    @Test func clipboardSequencesAreIgnored() async {
        let pasteboard = NSPasteboard.general
        let count = pasteboard.changeCount
        let session = TerminalSession()
        // OSC 52 写入后再查询。查询若被应答，cat 会把回复显示出来。
        session.launch(shell("printf '\\033]52;c;aGlqYWNr\\007\\033]52;c;?\\007'; echo done; cat"))
        #expect(await wait { session.text.contains("done") })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(pasteboard.changeCount == count)
        #expect(!session.text.contains("52;c"))
        await session.close()
    }

    @Test func onlyWebLinksCanBeOpened() {
        #expect(TerminalGuardian.openableURL("https://example.com/a") != nil)
        for link in ["file:///etc/passwd", "ssh://host", "javascript:alert(1)", "https://", "x-app://run"] {
            #expect(TerminalGuardian.openableURL(link) == nil)
        }
    }

    @Test func scrollbackHasLineAndByteLimits() {
        #expect(TerminalSession.scrollbackLines(columns: 80) == 10_000)
        #expect(TerminalSession.scrollbackLines(columns: 1000) * 1000 * 16 <= TerminalSession.maximumScrollbackBytes)
    }
}

extension TerminalSessions {
    @Test func readingOutputWhileTheProcessKeepsWriting() async throws {
        let session = TerminalSession()
        let view = try #require(session.view as? WorkspaceTerminalView)
        view.suspendsRenderingWhenNotVisible = false
        let window = NSWindow(contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = view
        let surface = try #require(view.superview)
        window.appearance = NSAppearance(named: .aqua)
        window.makeFirstResponder(view)
        #expect(view.caretViewTracksFocus)
        let script = """
        printf '\\033[?2004h'
        seq 1001 1800
        read input
        seq 1801 7000
        read input
        """
        try #require(session.launch(shell(script)))
        let process = session.state
        try #require(await wait { session.text.contains("1800") })
        view.scrollTo(row: 100)
        let before = view.visibleRowsText(0..<3)
        #expect(before.first?.hasPrefix("1101") == true)
        #expect(view.latestButton?.isHidden == false)
        #expect(view.latestButton?.accessibilityLabel() == "回到最新输出")
        view.setSelectionRange(start: .init(col: 0, row: 100), end: .init(col: 4, row: 100))
        #expect(view.getSelection() == "1101")
        let size = view.font.pointSize
        view.increaseTerminalFont(nil)
        #expect(view.font.pointSize == size && view.getSelection() == "1101")
        session.send("more\n")
        try #require(await wait { session.text.contains("7000") })
        #expect(view.visibleRowsText(0..<3) == before && view.getSelection() == "1101")
        view.selectNone()
        let original = view.terminalDimensions
        view.increaseTerminalFont(nil)
        #expect(view.font.pointSize == size + 1 && view.terminalDimensions.rows < original.rows)
        #expect(view.visibleRowsText(0..<3) == before)
        view.decreaseTerminalFont(nil)
        view.decreaseTerminalFont(nil)
        #expect(view.font.pointSize == size - 1)
        view.resetTerminalFont(nil)
        #expect(view.font.pointSize == size && view.terminalDimensions.cols == original.cols)
        #expect(view.terminalStateSnapshot().bracketedPasteMode)
        #expect(view.visibleRowsText(0..<3) == before && window.firstResponder === view && session.state == process)
        // 隐藏窗口没有正常显示节拍。按实际折叠和恢复路径让 SwiftTerm 提交当前帧。
        view.isHidden = true
        view.isHidden = false
        window.makeFirstResponder(view)
        for _ in 0..<4 {
            window.layoutIfNeeded()
            surface.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
        let button = try #require(view.latestButton)
        let point = NSPoint(x: button.frame.midX, y: button.frame.midY)
        #expect(view.hitTest(point) === button && !button.isHidden)
        // 浅色窗口里的黑色终端不能透过按钮遮住标签。
        let backing = try #require(button.bitmapImageRepForCachingDisplay(in: button.bounds))
        button.cacheDisplay(in: button.bounds, to: backing)
        let background = try #require(backing.colorAt(x: backing.pixelsWide / 10, y: backing.pixelsHigh / 2))
        #expect(background.alphaComponent > 0.95)
        #expect(view.visibleRowsText(0..<3) == before)
        if let path = ProcessInfo.processInfo.environment["WORKSPACE_RENDER_DIR"] {
            // 终端的底色由图层绘制。窗口的 cacheDisplay 会漏掉这一层。
            view.display()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext)
            let layer = try #require(view.layer)
            layer.render(in: context)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path).appendingPathComponent("scroll.png"))
        }
        view.returnToLatest(nil)
        #expect(view.scrollPosition == 1 && view.latestButton?.isHidden == true)
        #expect(window.firstResponder === view && session.state == process)
        await session.close()
    }
}
