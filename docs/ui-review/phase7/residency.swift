// 配合 WorkspaceBench 的 markdownSample 和 footprintMiB 编译。只排版，不绘制位图。
@MainActor func checkReader() async {
    _ = NSApplication.shared
    #if EXTENDED
    let weakIdentity: NSPointerFunctions.Options = [.weakMemory, .objectPointerPersonality]
    let texts = NSHashTable<NSTextView>(options: weakIdentity)
    let layouts = NSHashTable<NSLayoutManager>(options: weakIdentity)
    let storage = NSHashTable<NSTextStorage>(options: weakIdentity)
    let host = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
    defer { withExtendedLifetime(window) {} }
    if CommandLine.arguments.contains("attached") { window.contentView = host }
    #endif
    let handleEvents = CommandLine.arguments.contains("events")
    func pump() {
        guard handleEvents else { return }
        autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date()) }
    }
    func settle() async {
        guard handleEvents else {
            try? await Task.sleep(for: .seconds(5))
            return
        }
        let until = ContinuousClock.now + .seconds(5)
        while .now < until {
            pump()
            try? await Task.sleep(for: .milliseconds(16))
        }
    }
    let views = NSHashTable<ReaderView>.weakObjects()
    func sample(_ name: String) {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        print(String(format: "%@ physical %.1f heap %.1f alive %d", name, footprintMiB(),
                     Double(stats.size_in_use) / 1_048_576, views.allObjects.count))
        #if EXTENDED
        print("text,layout,storage", texts.allObjects.count, layouts.allObjects.count, storage.allObjects.count)
        #endif
    }
    func read(_ text: String) async {
        let view = ReaderView()
        views.add(view)
        #if EXTENDED
        if CommandLine.arguments.contains("attached") { host.addSubview(view) }
        texts.add(view.textView)
        layouts.add(view.textView.layoutManager!)
        #endif
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        view.layoutSubtreeIfNeeded()
        view.load(MarkdownSource(text), resources: .init(directory: "/nowhere", root: "/nowhere"), at: 1)
        await view.finishLoading()
        view.layoutSubtreeIfNeeded()
        #if EXTENDED
        storage.add(view.textView.textStorage!)
        #endif
        #if UI_REFERENCE
        view.cancel()
        #else
        view.close()
        #endif
        #if EXTENDED
        if CommandLine.arguments.contains("attached") { view.removeFromSuperview() }
        #endif
    }
    let small = markdownSample(bytes: 64 << 10)
    #if EXTENDED
    let limit = 320
    #else
    let large = markdownSample(bytes: 10 << 20)
    let limit = 120
    #endif
    for count in 1...limit {
        await read(small)
        pump()
        if count % 100 == 20 {
            await settle()
            sample("64 KiB × \(count)")
        }
    }
    #if !EXTENDED
    for count in 1...3 {
        await read(large)
        sample("10 MiB × \(count)")
        await settle()
        sample("settled")
    }
    #endif
}
await checkReader()
