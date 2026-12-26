import Foundation
import GitKit
import Observation
import WorkspaceCore

public struct ProjectRecord: Codable, Equatable, Identifiable, Sendable {
    public var path: String
    public var lastOpened: Date
    public var isTrusted = false
    public var expanded: [String] = []
    /// 上次使用的视图，再次打开时沿用。
    public var view: ProjectView?
    /// 兼容原有项目记录，仅存放根目录下的相对路径。
    public var recentFiles: [RecentFile]?

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
}

/// 最近项目、信任状态和目录展开状态。同一项目在多个窗口中共用一份会话。
@MainActor @Observable
public final class ProjectLibrary {
    public private(set) var records: [ProjectRecord] = []
    @ObservationIgnored private let file: JSONFile<[ProjectRecord]>
    @ObservationIgnored let client: GitClient?
    @ObservationIgnored private var sessions: [String: WeakSession] = [:]

    private struct WeakSession { weak var value: ProjectSession? }
    private static let limit = 20

    public init(paths: AppPaths, client: GitClient? = GitClient.system()) {
        file = JSONFile(url: paths.projectsFile, version: 1)
        self.client = client
        if case let .loaded(saved) = file.load() { records = saved }
    }

    /// 文件夹不存在时返回 nil。恢复面板或从访达打开单个文件时不改动最近项目。
    public func open(_ path: String, remembers: Bool = true) -> ProjectSession? {
        // 统一为真实路径，否则与文件事件和 Git 返回的路径对不上。
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        let path = String(cString: real)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        var record = records.first { $0.path == path } ?? ProjectRecord(path: path, lastOpened: .now)
        if remembers {
            record.lastOpened = .now
            records = ([record] + records.filter { $0.path != path }).prefix(Self.limit).map { $0 }
            save()
        }
        if let session = sessions[path]?.value { return session }
        let session = ProjectSession(record: record, library: self)
        sessions = sessions.filter { $0.value.value != nil }
        sessions[path] = WeakSession(value: session)
        return session
    }

    /// 只在主动打开目录时使用。恢复的面板仍以布局中保存的工具为准。
    public func preferredView(for path: String) -> ProjectView {
        records.first { $0.path == path }?.view ?? .files
    }

    public func forget(_ path: String) {
        sessions[path]?.value?.removeRecent(nil)
        records.removeAll { $0.path == path }
        save()
    }

    func update(_ path: String, _ change: (inout ProjectRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.path == path }) else { return }
        change(&records[index])
        save()
    }

    private func save() { try? file.save(records) }
}
