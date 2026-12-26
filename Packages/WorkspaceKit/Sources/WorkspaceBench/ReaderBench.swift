import AppKit
@_spi(Bench) import ProjectKit
import ReaderKit

/// 固定的 Markdown 样本：标题、中英文正文、列表、代码、表格和引用。
func markdownSample(bytes: Int) -> String {
    var unit = ""
    for index in 0..<20 {
        unit += "## 标题 \(index)\n\n这是 **正文** 与 `code` 和 [链接](https://example.com/\(index))。English mixed text here for wrapping，一段较长的正文用于检查换行。\n\n"
        unit += "- 项目一\n- [x] 完成\n\n```swift\nlet value = \(index)\nprint(value)\n```\n\n| 名称 | 数值 |\n|---|---:|\n| 甲 | \(index) |\n\n> 引用\n\n"
    }
    return String(repeating: unit, count: max(1, bytes / unit.utf8.count))
}

/// 分配器会长时间保留位图释放后的空闲大块，使内存读数虚高。`memory` 模式只排版不绘制。
@MainActor var drawsBitmaps = true

@MainActor func draw(_ view: NSView) {
    view.layoutSubtreeIfNeeded()
    guard drawsBitmaps else { return }
    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: image)
}

func milliseconds(since start: ContinuousClock.Instant) -> Double { (ContinuousClock.now - start) / .milliseconds(1) }

/// 从读取文件到首屏绘制完成，画到内存位图。用法：WorkspaceBench reader
@MainActor func runReaderBench() async {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-reader-\(getpid())")
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    func measure(_ name: String, _ text: String, _ mode: MarkdownMode, runs: Int) async {
        let path = folder.appendingPathComponent("a.md").path
        try! Data(text.utf8).write(to: URL(fileURLWithPath: path))
        var first: [Double] = [], full: [Double] = [], stalls: [Double] = [], switches: [Double] = []
        for _ in 0..<runs {
            let start = ContinuousClock.now
            let preview = await MarkdownPreview.load(path, mode: mode, size: NSSize(width: 900, height: 700))
            draw(preview.view)
            first.append(milliseconds(since: start))
            // 其余内容分段到达时，主线程单次被占用的最长时间。
            var longest = 0.0, last = ContinuousClock.now
            let monitor = Task { @MainActor in
                while !Task.isCancelled { await Task.yield(); longest = max(longest, milliseconds(since: last)); last = .now }
            }
            await preview.finish()
            monitor.cancel()
            full.append(milliseconds(since: start))
            stalls.append(longest)
            let begin = ContinuousClock.now
            preview.mode = mode == .source ? .reading : .source
            draw(preview.view)
            switches.append(milliseconds(since: begin))
            preview.close()
        }
        for (metric, samples) in [("paint", first), ("full", full), ("stall", stalls), ("switch", switches)] {
            print(String(format: "READ %@ %@ n=%d first=%.2f p50=%.2f p95=%.2f max=%.2f",
                         name, metric, samples.count, samples[0], percentile(samples, 0.5), percentile(samples, 0.95), samples.max()!))
        }
        print(String(format: "\(name)　首屏 中位数 %.0f / P95 %.0f ms，全部送达 %.0f ms，主线程最长占用 P95 %.0f ms，切换 P95 %.0f ms（%d 次）",
                     percentile(first, 0.5), percentile(first, 0.95), percentile(full, 0.5), percentile(stalls, 0.95), percentile(switches, 0.95), runs))
    }
    await measure("1 MiB 阅读", markdownSample(bytes: 1 << 20), .reading, runs: 30)
    await measure("10 MiB 源码", markdownSample(bytes: 10 << 20), .source, runs: 30)
    await measure("10 MiB 阅读", markdownSample(bytes: 10 << 20), .reading, runs: 3)
    await measure("单个 1 MiB 代码块", "```\n" + String(repeating: "let value = 1 // 说明\n", count: 45_000) + "```\n", .reading, runs: 3)
    await measure("一万行表格", "| 甲 | 乙 | 丙 |\n|---|---|---|\n" + String(repeating: "| 一 | two | 三 |\n", count: 10_000), .reading, runs: 3)
    print(String(format: "footprint_mib %.1f", footprintMiB()))
    try? await Task.sleep(for: .seconds(5))
    print(String(format: "settled_footprint_mib %.1f", footprintMiB()))
}
