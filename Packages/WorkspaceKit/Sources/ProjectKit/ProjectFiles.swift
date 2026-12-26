import Foundation
import GitKit

/// 搜索范围内的路径均相对于 ProjectSession.path。禁止路径穿越，包括任一层被换成的链接。
enum ProjectFiles {
    static let ignored = Set([".build", "build", "dist", "DerivedData", "node_modules", "Pods", "vendor", "target", ".venv", "Carthage", ".gradle"])

    static func valid(_ relative: String) -> Bool {
        !relative.isEmpty && !relative.utf8.contains(0) &&
        relative.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git"
        }
    }

    static func relative(_ path: String, in root: String) -> String? {
        let prefix = root == "/" ? "/" : root + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let name = String(path.dropFirst(prefix.count))
        return valid(name) ? name : nil
    }

    static func broad(_ root: String) -> Bool {
        root == "/" || root == "/Users" || root == FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
    }

    struct Identity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanos: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanos = info.st_mtimespec.tv_nsec
        }
    }

    /// 只取元数据。读正文时再用 O_NOFOLLOW_ANY 打开并检查同一个文件描述符。
    static func identity(_ path: String, denied: () -> Void = {}) -> Identity? {
        let fd = open(path, O_EVTONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == EACCES || errno == EPERM { denied() }
            return nil
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Identity(info)
    }
}

struct FileListing: Sendable {
    var entries: [FileCandidate] = []
    var directories: Set<String> = []
    var skipped: Set<String> = []
    var failure: String?
}

/// 只读文件名。全量枚举和局部更新均在后台完成，首批结果不等待全部子目录。
private struct FileScanner {
    let root: String
    let git: GitClient?
    let includeIgnored: Bool
    let publish: @Sendable ([FileCandidate]) -> Void
    var listing: FileListing
    private var sent = 0

    init(root: String, git: GitClient?, includeIgnored: Bool, previous: FileListing,
         publish: @escaping @Sendable ([FileCandidate]) -> Void) {
        self.root = root
        self.git = git
        self.includeIgnored = includeIgnored
        self.publish = publish
        self.listing = previous
        sent = previous.entries.count
        listing.failure = nil
    }

    private mutating func append(_ name: String) {
        listing.entries.append(FileCandidate(name))
        if listing.entries.count - sent >= (sent == 0 ? 128 : 4096) {
            publish(Array(listing.entries[sent...]))
            sent = listing.entries.count
        }
    }

    private mutating func forgetSubtree(_ name: String) {
        let prefix = name + "/"
        listing.entries.removeAll { $0.path == name || $0.path.hasPrefix(prefix) }
        listing.directories = listing.directories.filter { $0 != name && !$0.hasPrefix(prefix) }
        listing.skipped = listing.skipped.filter { $0 != name && !$0.hasPrefix(prefix) }
    }

    mutating func scan(_ changed: Set<String>) async -> FileListing {
        if let git, !includeIgnored {
            do {
                // 路径相对于当前项目，即使只打开了工作树的子目录。局部更新也限于发生变化的分支。
                let paths = changed.contains("") ? ["."] : changed.sorted()
                let output = try await git.run(["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--"] + paths,
                                               in: URL(fileURLWithPath: root), access: .restricted, literalPaths: true)
                if changed.contains("") { listing = FileListing() } else { for name in changed { forgetSubtree(name) } }
                if output.isTruncated || !output.errors.isEmpty { listing.failure = "Git 清单不完整，可勾选「包含已忽略」改用目录遍历" }
                var seen = Set<String>()
                let parts = output.data.split(separator: 0)
                for part in parts.dropLast(output.data.last == 0 ? 0 : 1) {
                    if Task.isCancelled { break }
                    guard let name = String(bytes: part, encoding: .utf8), ProjectFiles.valid(name),
                          !name.split(separator: "/").dropLast().contains(where: { ProjectFiles.ignored.contains(String($0)) }),
                          seen.insert(name).inserted else { continue }
                    guard ProjectFiles.identity(root + "/" + name, denied: { listing.skipped.insert(name) }) != nil else { continue }
                    append(name)
                }
            } catch {
                listing.failure = "无法读取 Git 清单，请重试或勾选「包含已忽略」"
            }
        } else {
            var queue = Array(changed)
            var visited = Set<String>()
            while let name = queue.popLast(), !Task.isCancelled {
                guard visited.insert(name).inserted else { continue }
                // 普通目录事件只重读该层和新出现的子树，删除、改名时丢弃旧前缀。
                let children = readDirectory(name)
                if listing.directories.contains(name) {
                    let removed = listing.directories.filter { !$0.isEmpty && FileCandidate.parent($0) == name && !children.contains($0) }
                    for child in removed { forgetSubtree(child) }
                }
                listing.directories.insert(name)
                queue.append(contentsOf: children.subtracting(listing.directories))
            }
        }
        if !Task.isCancelled { listing.entries.sort { $0.path < $1.path } }
        return listing
    }

    private mutating func readDirectory(_ name: String) -> Set<String> {
        if listing.directories.contains(name) { listing.entries.removeAll { $0.directory == name } }
        let path = name.isEmpty ? root : root + "/" + name
        let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0, let directory = fdopendir(fd) else {
            if fd >= 0 { close(fd) }
            listing.skipped.insert(name)
            if name.isEmpty { listing.failure = "没有权限或项目已移动，请检查目录后重试" }
            return []
        }
        defer { closedir(directory) }
        listing.skipped.remove(name)
        var children = Set<String>()
        while !Task.isCancelled, let entry = readdir(directory) {
            let length = Int(entry.pointee.d_namlen)
            guard let component = withUnsafeBytes(of: &entry.pointee.d_name, { String(bytes: $0.prefix(length), encoding: .utf8) }),
                  component != ".", component != "..", component.lowercased() != ".git" else { continue }
            let relative = name.isEmpty ? component : name + "/" + component
            var type = Int32(entry.pointee.d_type)
            if type == DT_UNKNOWN {
                var info = stat()
                guard fstatat(fd, component, &info, AT_SYMLINK_NOFOLLOW) == 0 else { listing.skipped.insert(relative); continue }
                type = Int32(info.st_mode & S_IFMT) >> 12
            }
            if type == DT_DIR {
                if includeIgnored || !ProjectFiles.ignored.contains(component) { children.insert(relative) }
            } else if type == DT_REG, includeIgnored || component != ".DS_Store" {
                append(relative)
            }
        }
        return children
    }
}

/// 同根面板共享清单；观察者各自取消查询，并用稳定的相对路径保持选择。
@MainActor final class ProjectFileIndex {
    let root: String
    private(set) var listing = FileListing()
    private(set) var scanning = false
    private(set) var includeIgnored = false
    private(set) var usesGit = false
    private var client: GitClient?
    private var started = false
    private var task: Task<Void, Never>?
    private var pending: Set<String> = []
    private var generation = 0
    private var observers: [UUID: () -> Void] = [:]

    init(root: String) { self.root = root }
    deinit { task?.cancel() }

    func observe(_ id: UUID, _ changed: @escaping () -> Void) {
        observers[id] = changed
        if !started { rebuild() }
    }

    func remove(_ id: UUID) { observers[id] = nil }

    func releaseCache() {
        generation += 1
        task?.cancel()
        task = nil
        pending = []
        listing = FileListing()
        scanning = false
        started = false
    }

    func configure(client: GitClient?, includeIgnored: Bool) {
        guard (client != nil) != usesGit || self.includeIgnored != includeIgnored else { return }
        self.client = client
        usesGit = client != nil
        self.includeIgnored = includeIgnored
        if started { rebuild() }
    }

    func rebuild() {
        started = true
        generation += 1
        task?.cancel()
        pending = []
        listing = FileListing()
        if ProjectFiles.broad(root) {
            scanning = false
            listing.failure = "范围过大，请把具体子目录作为项目打开"
            notify()
            return
        }
        scan([""], initial: true)
    }

    func changed(_ directories: [String], recursive: Bool) {
        guard started, !ProjectFiles.broad(root) else { return }
        for path in directories {
            if path == root { pending.insert("") }
            else if let name = ProjectFiles.relative(path, in: root),
                    includeIgnored || !name.split(separator: "/").contains(where: { ProjectFiles.ignored.contains(String($0)) }) {
                pending.insert(name)
            }
        }
        if recursive, !pending.isEmpty { rebuild() }
        else if !scanning { drain() }
    }

    private func drain() {
        guard !pending.isEmpty else { return }
        let paths = pending
        pending = []
        scan(paths, initial: false)
    }

    private func notify() { for update in observers.values { update() } }

    private func scan(_ paths: Set<String>, initial: Bool) {
        scanning = true
        notify()
        generation += 1
        let token = generation
        task = Task.detached(priority: .userInitiated) { [weak self, root, client, includeIgnored, listing] in
            var scanner = FileScanner(root: root, git: client, includeIgnored: includeIgnored, previous: listing) { [weak self] batch in
                guard initial else { return }
                Task { @MainActor in
                    guard let self, self.scanning, token == self.generation else { return }
                    self.listing.entries.append(contentsOf: batch)
                    self.notify()
                }
            }
            let result = await scanner.scan(paths)
            guard !Task.isCancelled else { return }
            await self?.finish(result, token: token)
        }
    }

    private func finish(_ result: FileListing, token: Int) {
        guard token == generation else { return }
        listing = result
        scanning = false
        notify()
        drain()
    }
}
