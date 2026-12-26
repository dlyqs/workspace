// 复用同一份项目 Markdown 预览，不生成位图。往返一次为阅读 → 源码 → 阅读。
@MainActor func checkModeSwitches() async throws {
    _ = NSApplication.shared
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
    try Data(markdownSample(bytes: 1 << 20).utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let preview = await MarkdownPreview.load(url.path, mode: .reading, size: NSSize(width: 900, height: 700))
    defer { preview.close() }
    await preview.finish()
    for count in 1...320 {
        preview.mode = .source
        preview.view.layoutSubtreeIfNeeded()
        await Task.yield()
        preview.mode = .reading
        preview.view.layoutSubtreeIfNeeded()
        await Task.yield()
        if count % 100 == 20 {
            try await Task.sleep(for: .seconds(5))
            print(String(format: "roundtrip %d physical %.1f", count, footprintMiB()))
        }
    }
}
try await checkModeSwitches()
