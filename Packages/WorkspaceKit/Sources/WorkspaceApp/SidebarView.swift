import ProjectKit
import SSHKit
import SwiftUI
import WorkbenchKit

struct SidebarActions {
    var newTerminal: () -> Void
    var showAccounts: () -> Void
    var detachAccounts: () -> Void
    var connect: (SSHProfile) -> Void
}

/// 侧栏的展示状态。界面状态放在模型中，不使用依赖 Xcode 宏插件的 `@State`。
@MainActor @Observable
final class SidebarModel {
    let library: SSHLibrary
    @ObservationIgnored let actions: SidebarActions
    let project: ProjectWindowModel
    var draft: SSHProfileDraft?
    var deleting: SSHProfile?
    var deleteFailed = false

    init(library: SSHLibrary, project: ProjectWindowModel, actions: SidebarActions) {
        self.library = library
        self.project = project
        self.actions = actions
    }

    func edit(_ profile: SSHProfile?) {
        draft = SSHProfileDraft(library: library, original: profile) { [weak self] in self?.draft = nil }
    }

    func delete(_ profile: SSHProfile) {
        do { try library.delete(profile.id) } catch { deleteFailed = true }
    }
}

struct SidebarView: View {
    @Bindable var project: ProjectWindowModel
    let model: SidebarModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("侧栏", selection: $project.mode) {
                Text("工作台").tag(ProjectWindowModel.SidebarMode.workbench)
                Text("项目").tag(ProjectWindowModel.SidebarMode.project)
                Text("提交").tag(ProjectWindowModel.SidebarMode.commit)
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 10).padding(.vertical, 6)
            Group {
                switch project.mode {
                case .workbench: WorkbenchSidebar(model: model)
                case .project: ProjectSidebar(model: project)
                case .commit: CommitSidebar(model: project)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

struct WorkbenchSidebar: View {
    @Bindable var model: SidebarModel

    var body: some View {
        List {
            Section("本机") {
                row("新建终端", "terminal", model.actions.newTerminal)
                row("账号", "person.crop.circle", model.actions.showAccounts)
                    .contextMenu { Button("在新窗口打开") { model.actions.detachAccounts() } }
            }
            Section("VPS") {
                ForEach(model.library.profiles) { profile in
                    row(profile.name, "server.rack") { model.actions.connect(profile) }
                        .help("连接 \(profile.host)")
                        .contextMenu {
                            Button("连接") { model.actions.connect(profile) }
                            Button("编辑") { model.edit(profile) }
                            Button("删除", role: .destructive) { model.deleting = profile }
                        }
                }
                row("添加 VPS", "plus") { model.edit(nil) }
            }
        }
        .listStyle(.sidebar)
        .sheet(item: $model.draft) { SSHProfileForm(draft: $0) }
        .confirmationDialog(
            "删除此 VPS？", isPresented: Binding(get: { model.deleting != nil }, set: { if !$0 { model.deleting = nil } }),
            presenting: model.deleting) { profile in
            Button("删除", role: .destructive) { model.delete(profile) }
        } message: { Text("将删除“\($0.name)”的配置和钥匙串中的密码。已打开的连接不受影响。") }
        .alert("无法删除", isPresented: $model.deleteFailed) {} message: { Text("请解锁钥匙串后重试。") }
    }

    private func row(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// 编辑中的 VPS 配置。
@MainActor @Observable
final class SSHProfileDraft: Identifiable {
    enum Method: Hashable { case password, key, agent }

    var name: String
    var host: String
    var port: String
    var user: String
    var method = Method.password
    var keyPath = ""
    var password = ""
    private(set) var error: String?
    private(set) var isSaving = false
    let isNew: Bool
    @ObservationIgnored let id: UUID
    @ObservationIgnored private let library: SSHLibrary
    @ObservationIgnored let finish: () -> Void

    init(library: SSHLibrary, original: SSHProfile?, finish: @escaping () -> Void) {
        self.library = library
        self.finish = finish
        isNew = original == nil
        id = original?.id ?? UUID()
        name = original?.name ?? ""
        host = original?.host ?? ""
        port = original?.port.map(String.init) ?? ""
        user = original?.user ?? ""
        switch original?.authentication {
        case let .key(path): method = .key; keyPath = path
        case .agent: method = .agent
        default: break
        }
    }

    func save() {
        let host = host.trimmingCharacters(in: .whitespaces), user = user.trimmingCharacters(in: .whitespaces)
        let portText = port.trimmingCharacters(in: .whitespaces)
        guard portText.isEmpty || Int(portText) != nil else { error = "端口应为 1 到 65535 的数字"; return }
        let authentication: SSHProfile.Authentication = switch method {
        case .password: .password
        case .key: .key(path: keyPath)
        case .agent: .agent
        }
        let profile = SSHProfile(id: id, name: name.isEmpty ? host : name, host: host,
                                 port: Int(portText), user: user.isEmpty ? nil : user, authentication: authentication)
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await library.save(profile, password: method == .password ? password : nil)
                finish()
            } catch let problem as SSHProfile.Problem {
                self.error = switch problem {
                case .host: "主机不能为空，也不能包含空格、@ 或以 - 开头"
                case .port: "端口应为 1 到 65535 的数字"
                case .user: "用户名不能包含空格或以 - 开头"
                case .keyPath: "找不到该密钥文件"
                }
            } catch is KeychainError {
                self.error = "无法写入钥匙串，请解锁后重试"
            } catch {
                self.error = "无法保存，请检查 SSH 配置后重试"
            }
        }
    }
}

struct SSHProfileForm: View {
    @Bindable var draft: SSHProfileDraft

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("名称", text: $draft.name, prompt: Text("可选"))
                TextField("主机", text: $draft.host, prompt: Text("地址或 SSH 配置别名"))
                TextField("端口", text: $draft.port, prompt: Text("默认 22"))
                TextField("用户", text: $draft.user, prompt: Text("默认采用 SSH 配置"))
                Picker("认证方式", selection: $draft.method) {
                    Text("密码").tag(SSHProfileDraft.Method.password)
                    Text("密钥文件").tag(SSHProfileDraft.Method.key)
                    Text("ssh-agent").tag(SSHProfileDraft.Method.agent)
                }
                if draft.method == .password {
                    SecureField("密码", text: $draft.password, prompt: Text(draft.isNew ? "留空则每次询问" : "留空则保持不变"))
                }
                if draft.method == .key {
                    HStack {
                        TextField("密钥路径", text: $draft.keyPath, prompt: Text("~/.ssh/id_ed25519"))
                        Button("选择") { chooseKey() }
                    }
                }
                if let error = draft.error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("取消") { draft.finish() }.keyboardShortcut(.cancelAction)
                Button("保存") { draft.save() }.keyboardShortcut(.defaultAction).disabled(draft.host.isEmpty || draft.isSaving)
            }
            .padding()
        }
        .frame(width: 440)
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        if panel.runModal() == .OK, let url = panel.url { draft.keyPath = url.path }
    }
}
