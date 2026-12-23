import SSHKit
import SwiftUI
import WorkbenchKit

/// 编辑中的服务器配置。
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
