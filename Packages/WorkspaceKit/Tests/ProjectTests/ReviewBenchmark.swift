import AppKit
import GitKit
@testable import ProjectKit
import SwiftUI
import Testing
import WorkspaceCore

/// 旧版和候选共用同一夹具。只测已有状态下的选择到离屏绘制，不启动应用。
@Suite @MainActor struct ReviewBenchmark {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKSPACE_DIFF_BENCH"] == "1"))
    func firstPaint() async throws {
        try await withFixture { box in
            try await box.git("init", "-q")
            let names = ["A.swift", "B.swift"]
            for name in names { try box.write(name, (1...100).map { "let old\($0) = 0\n" }.joined()) }
            try await box.commit("初版")
            for name in names { try box.write(name, (1...100).map { "let value\($0) = \"\(name)\"\n" }.joined()) }
            let session = try await box.session()
            let changes = try #require(session.status?.changes)
            try #require(changes.map(\.path) == names)

            @MainActor func code(_ view: NSView) -> CodeContainer? {
                if let code = view as? CodeContainer { return code }
                for child in view.subviews { if let found = code(child) { return found } }
                return nil
            }

            var first = [Double](), hot = [Double](), feedback = [Double]()
            for _ in 0..<30 {
                let panel = box.window(session, ProjectPane(path: session.path, view: .git))
                defer { panel.close() }
                let holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 540), styleMask: [.borderless], backing: .buffered, defer: true)
                let view = NSHostingView(rootView: ChangeView(model: panel.changes, actions: panel.actions, openExternally: { _ in }))
                holder.contentView = view
                holder.layoutIfNeeded()
                for (i, change) in changes.enumerated() {
                    let start = ContinuousClock.now
                    panel.show(change)
                    feedback.append((ContinuousClock.now - start) / .milliseconds(1))
                    await panel.changes.finishLoading()
                    try await wait {
                        view.layoutSubtreeIfNeeded()
                        return code(view)?.textView.string.contains(change.path) == true
                    }
                    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    let elapsed = (ContinuousClock.now - start) / .milliseconds(1)
                    try #require(code(view)?.textView.lines?.count == 201 && panel.changes.change == change)
                    if i == 0 { first.append(elapsed) } else { hot.append(elapsed) }
                }
                holder.contentView = nil
            }
            for (name, data) in [("selection", feedback), ("first", first), ("hot", hot)] {
                let sorted = data.sorted()
                print("DIFF \(name) n=\(data.count) first=\(data[0]) p50=\(sorted[(data.count - 1) / 2]) p95=\(sorted[Int(ceil(Double(data.count) * 0.95)) - 1]) max=\(sorted.last!)")
            }
        }
    }
}
