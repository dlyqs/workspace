import Foundation
import GitKit
import Observation

/// 由窗口提供的能力。
public struct ProjectWindowHost {
    public var present: @MainActor (OperationPrompt) -> Void
    public var chooseFolder: @MainActor () -> Void
    public var openFile: @MainActor (ProjectSession, _ path: String, _ inNewPanel: Bool) -> Void
    public var openLog: @MainActor (ProjectSession) -> Void
    public var showChange: @MainActor (ProjectSession, GitFileChange) -> Void
    public var openTerminal: @MainActor (_ directory: String) -> Void
    /// 当前聚焦的文件面板所显示的文件。
    public var currentFile: @MainActor () -> String?
    public var openExternally: @MainActor (_ path: String) -> Void
    public var projectChanged: @MainActor (_ path: String?) -> Void

    public init(present: @escaping @MainActor (OperationPrompt) -> Void, chooseFolder: @escaping @MainActor () -> Void,
                openFile: @escaping @MainActor (ProjectSession, String, Bool) -> Void, openLog: @escaping @MainActor (ProjectSession) -> Void,
                showChange: @escaping @MainActor (ProjectSession, GitFileChange) -> Void, openTerminal: @escaping @MainActor (String) -> Void,
                currentFile: @escaping @MainActor () -> String?, openExternally: @escaping @MainActor (String) -> Void,
                projectChanged: @escaping @MainActor (String?) -> Void) {
        self.present = present
        self.chooseFolder = chooseFolder
        self.openFile = openFile
        self.openLog = openLog
        self.showChange = showChange
        self.openTerminal = openTerminal
        self.currentFile = currentFile
        self.openExternally = openExternally
        self.projectChanged = projectChanged
    }
}

/// 一个窗口的当前项目与侧栏状态。
@MainActor @Observable
public final class ProjectWindowModel {
    public enum SidebarMode: Hashable, Sendable { case workbench, project, commit }

    public let library: ProjectLibrary
    public var mode = SidebarMode.workbench
    public private(set) var session: ProjectSession?
    public private(set) var actions: GitActions?
    public private(set) var openFailure: String?
    var showsBranches = false { didSet { if showsBranches { branchFilter = "" } } }
    var branchFilter = ""
    var showsNotice = false
    var selectedChange: GitFileChange.ID?
    @ObservationIgnored let host: ProjectWindowHost

    public init(library: ProjectLibrary, host: ProjectWindowHost) {
        self.library = library
        self.host = host
    }

    public func open(_ path: String, showsProject: Bool = true) {
        guard let session = library.open(path) else {
            openFailure = "找不到文件夹 \(path)"
            return
        }
        openFailure = nil
        guard session !== self.session else { return }
        self.session = session
        actions = GitActions(session: session, present: host.present)
        selectedChange = nil
        if showsProject { mode = .project }
        host.projectChanged(session.path)
    }

    public func closeProject() {
        session = nil
        actions = nil
        mode = .workbench
        host.projectChanged(nil)
    }

    public func chooseFolder() { host.chooseFolder() }
    public var hasCurrentFile: Bool { host.currentFile() != nil }
    public func showLog() { if let session, session.repository != nil { host.openLog(session) } }

    public func locateCurrentFile() {
        guard let session, let path = host.currentFile() else { return }
        mode = .project
        Task { await session.tree.reveal(path) }
    }

    func show(_ change: GitFileChange) {
        guard let session else { return }
        selectedChange = change.id
        host.showChange(session, change)
    }
}
