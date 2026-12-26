import Foundation
import Observation

private struct TextScan: Sendable {
    struct Cursor: Sendable {
        var file = 0
        var skip = 0
    }
    struct Page: Sendable {
        var hits: [TextHit] = []
        var skipped = 0
        var truncated = 0
        var files = 0
        var next: Cursor?
    }

    static let limit = 300
    let root: String
    let query: TextQuery
    let entries: [FileCandidate]
    let cursor: Cursor

    private func read(_ index: Int, limit: Int) -> Page {
        var result = Page()
        let relative = entries[index].path
        guard !Task.isCancelled, query.includes(relative) else { return result }
        let path = root + "/" + relative
        result.files = 1
        guard ProjectFiles.valid(relative), let identity = ProjectFiles.identity(path), !Task.isCancelled,
              case let .text(text, truncated) = FileViewerModel.read(path, restricted: true),
              ProjectFiles.identity(path) == identity else { result.skipped = 1; return result }
        if truncated { result.truncated = 1 }
        var skip = index == cursor.file ? cursor.skip : 0
        query.enumerate(text, truncated: truncated, path: relative, identity: identity) { hit in
            if skip > 0 { skip -= 1 }
            else { result.hits.append(hit) }
            return result.hits.count < limit
        }
        return result
    }

    /// 最多四份文件同时在内存中。每批按清单顺序合并，下一页可从同一文件内的下一处继续。
    func run(deliver: @Sendable (Page, Bool) async -> Void) async {
        var page = Page(), last = ContinuousClock.now
        for first in stride(from: cursor.file, to: entries.count, by: 4) {
            guard !Task.isCancelled else { return }
            let count = min(4, entries.count - first), remaining = Self.limit + 1 - page.hits.count
            let batch = await withTaskGroup(of: (Int, Page).self) { group in
                for i in first..<(first + count) {
                    _ = group.addTaskUnlessCancelled { (i, read(i, limit: remaining)) }
                }
                var results: [(Int, Page)] = []
                for await item in group { results.append(item) }
                return results.sorted { $0.0 < $1.0 }
            }
            guard !Task.isCancelled else { return }
            let wasEmpty = page.hits.isEmpty
            for (i, result) in batch {
                let space = Self.limit - page.hits.count
                page.hits.append(contentsOf: result.hits.prefix(space))
                page.skipped += result.skipped
                page.truncated += result.truncated
                page.files += result.files
                if result.hits.count > space {
                    page.next = Cursor(file: i, skip: space + (i == cursor.file ? cursor.skip : 0))
                    await deliver(page, true)
                    return
                }
            }
            if (wasEmpty && !page.hits.isEmpty) || last.duration(to: .now) >= .milliseconds(60) {
                await deliver(page, false)
                last = .now
            }
        }
        if !Task.isCancelled { await deliver(page, true) }
    }
}

/// 一次查找持有一份路径快照。后台目录事件不反复扫描正文，刷新时才取新清单。
@Observable @MainActor public final class TextSearch {
    public let session: ProjectSession
    public var query = TextQuery() { didSet { if !closed && query != oldValue { restart() } } }
    public private(set) var results: [TextHit] = []
    public private(set) var position = 0
    public private(set) var searching = false
    public private(set) var status = "输入文字后开始查找"
    public private(set) var hasMore = false
    public private(set) var pageNumber = 1
    public private(set) var filesRead = 0
    public var selected: TextHit? { results.indices.contains(position) ? results[position] : nil }
    public var notice: String?
    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored public var showResults: (() -> Void)?
    @ObservationIgnored public var openSelected: (() -> Void)?
    @ObservationIgnored public var dismiss: (() -> Void)?
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private var index: ProjectFileIndex?
    @ObservationIgnored private let id = UUID()
    @ObservationIgnored private var listing = FileListing()
    @ObservationIgnored private var cursors = [TextScan.Cursor()]
    @ObservationIgnored private var next: TextScan.Cursor?
    @ObservationIgnored private var closed = false

    public init(session: ProjectSession) { self.session = session }
    deinit { task?.cancel() }

    public func close() {
        closed = true
        task?.cancel()
        task = nil
        detach()
        listing = FileListing()
        onChange = nil
        showResults = nil
        openSelected = nil
        dismiss = nil
        query = TextQuery()
        clear()
        status = ""
        searching = false
    }

    private func detach() {
        index?.remove(id)
        index = nil
    }

    private func clear() {
        results = []
        position = 0
        filesRead = 0
        next = nil
        hasMore = false
        notice = nil
    }

    public func select(_ hit: TextHit) {
        guard let row = results.firstIndex(where: { $0.id == hit.id }) else { return }
        onChange?()
        notice = nil
        position = row
    }

    public func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        select(results[min(max(0, position + delta), results.count - 1)])
    }

    public func refresh() { restart(refresh: true) }

    private func restart(refresh: Bool = false) {
        guard !closed else { return }
        onChange?()
        task?.cancel()
        detach()
        clear()
        listing = FileListing()
        cursors = [TextScan.Cursor()]
        pageNumber = 1
        if let problem = query.problem {
            searching = false
            status = problem
            return
        }
        searching = true
        status = "正在准备文件清单…"
        task = Task { [weak self, session] in
            // 先等信任及 Git 范围确定，避免在识别仓库期间读取本应忽略的正文。
            do {
                try await Task.sleep(for: .milliseconds(55))
                while !session.isLoaded { try await Task.sleep(for: .milliseconds(20)) }
                try Task.checkCancellation()
            } catch { return }
            self?.attach(refresh: refresh)
        }
    }

    private func attach(refresh: Bool) {
        let source: ProjectFileIndex
        if query.includeIgnored {
            source = ProjectFileIndex(root: session.path)
            source.configure(client: nil, includeIgnored: true)
        } else {
            source = session.fileIndex
            if refresh { source.rebuild() }
        }
        index = source
        source.observe(id) { [weak self] in self?.beginIfReady() }
        beginIfReady()
    }

    private func beginIfReady() {
        guard let index, !index.scanning else { return }
        listing = index.listing
        detach()
        scan()
    }

    public func changePage(_ delta: Int) {
        guard !closed, !searching else { return }
        if delta == 1, let next { cursors.append(next) }
        else if delta == -1, cursors.count > 1 { cursors.removeLast() }
        else { return }
        onChange?()
        clear()
        pageNumber = cursors.count
        scan()
    }

    private func scan() {
        searching = true
        status = "正在查找…"
        let scan = TextScan(root: session.path, query: query, entries: listing.entries, cursor: cursors.last!)
        task = Task.detached(priority: .userInitiated) { [weak self] in
            await scan.run { [weak self] page, finished in await self?.update(page, finished: finished) }
        }
    }

    private func update(_ page: TextScan.Page, finished: Bool) {
        guard !closed, !Task.isCancelled else { return }
        if results.count != page.hits.count { results = page.hits }
        filesRead = page.files
        searching = !finished
        next = page.next
        hasMore = next != nil
        var notes = [finished ? (results.isEmpty ? "没有命中，试试放宽筛选" : "本页 \(results.count) 处") : "正在查找 · 已读 \(filesRead) 个文件"]
        if hasMore { notes.append("已达 \(TextScan.limit) 处上限，下一页继续") }
        if let error = listing.failure { notes.append(error) }
        let skipped = listing.skipped.count + page.skipped
        if skipped > 0 { notes.append("跳过 \(skipped) 项（二进制、变动或无权访问）") }
        if page.truncated > 0 { notes.append("\(page.truncated) 个文件截断至前 10 MiB 的完整行") }
        status = notes.joined(separator: " · ")
    }
}
