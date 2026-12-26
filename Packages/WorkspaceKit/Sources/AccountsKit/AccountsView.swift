import SwiftUI
import WorkspaceCore

/// 账号总览。每个账号一张卡片，额度、重置时间和可用重置全部直接显示，趋势等次要内容放在菜单中。
public struct AccountsView: View {
    @Bindable var model: AccountsModel

    public init(model: AccountsModel) { self.model = model }

    public var body: some View {
        VStack(spacing: 0) {
            AccountsToolbar(model: model)
            if let message = model.message { banner(message, dismiss: model.dismissMessage) }
            if model.historyUnavailable { banner("无法写入额度历史，重启后不会保留。请检查磁盘空间") }
            if model.sections.isEmpty { empty } else { content }
        }
        .confirmationDialog("登录将保存在文件中", isPresented: Binding(get: { model.confirmingSignIn != nil }, set: { if !$0 { model.confirmingSignIn = nil } }),
                            presenting: model.confirmingSignIn) { service in
            Button("继续登录") { model.add(service) }
        } message: { Text(AccountText.signInNotice($0) ?? "") }
        .confirmationDialog("移除此账号？", isPresented: presence($model.removing), presenting: model.removing) { account in
            Button("移除", role: .destructive) { model.remove(account.id) }
        } message: { Text("“\(AccountText.displayName($0))” · \(AccountText.removalNotice($0))") }
        .confirmationDialog("清除额度历史？", isPresented: presence($model.clearing), presenting: model.clearing) { account in
            Button("清除", role: .destructive) { model.clearHistory(account.id) }
        } message: { Text("只删除“\(AccountText.displayName($0))”在本机记录的用量变化，账号和登录不受影响。") }
        .alert("账号别名", isPresented: presence($model.renaming), presenting: model.renaming) { account in
            TextField("别名", text: $model.draftAlias)
            Button("保存") { model.commitRename(account.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("留空则显示脱敏邮箱。") }
    }

    private var content: some View {
        GeometryReader { geometry in
            let spacing: CGFloat = 12, margin: CGFloat = geometry.size.width < 332 ? 8 : 16
            let width = geometry.size.width - margin * 2
            // 列宽不小于 320，过宽时不再拉伸，避免进度条横贯整个屏幕。
            let count = max(1, Int((width + spacing) / (320 + spacing)))
            let columns = Array(repeating: GridItem(.flexible(minimum: 0, maximum: 460), spacing: spacing, alignment: .top), count: count)
            let compact = width < 300
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(model.sections) { section in
                        VStack(alignment: .leading, spacing: 10) {
                            ServiceHeader(service: section.service)
                            ForEach(section.notices) { ConsentCard(state: $0, model: model, compact: compact).frame(maxWidth: 460 * CGFloat(count) + spacing * CGFloat(count - 1)) }
                            LazyVGrid(columns: columns, alignment: .leading, spacing: spacing) {
                                ForEach(section.rows) { AccountCard(row: $0, model: model, compact: compact) }
                            }
                        }
                    }
                }
                .frame(width: max(0, width), alignment: .leading)
                .padding(.horizontal, margin).padding(.top, 4).padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if model.isDiscovering {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("正在读取本机已登录的账号").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("没有找到已登录的账号", systemImage: "person.crop.circle")
            } description: {
                Text("在本机的 ChatGPT、Claude、Cursor 或 Antigravity 应用中登录后，额度会自动显示在这里。")
            } actions: {
                if model.hasIgnored { Button("恢复移除的账号") { model.restoreIgnored() } }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func banner(_ text: String, dismiss: (() -> Void)? = nil) -> some View {
        HStack(spacing: 8) {
            Label(text, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
            Spacer()
            if let dismiss { Button("关闭提示", systemImage: "xmark", action: dismiss).labelStyle(.iconOnly).buttonStyle(.borderless) }
        }
        .font(.callout).padding(.horizontal, 12).padding(.vertical, 8)
        .background(.orange.opacity(0.12), in: .rect(cornerRadius: 8))
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    private func presence(_ item: Binding<AccountState?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

private struct AccountsToolbar: View {
    let model: AccountsModel

    var body: some View {
        HStack(spacing: 4) {
            if model.isSigningIn {
                ProgressView().controlSize(.small)
                ViewThatFits(in: .horizontal) {
                    Text("请在浏览器中完成登录")
                    Text("登录中")
                    EmptyView()
                }.foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("取消") { model.cancelLogin() }.fixedSize().keyboardShortcut(.cancelAction)
            } else {
                ViewThatFits(in: .horizontal) {
                    TimelineView(.everyMinute) { context in
                        Text(model.isRefreshingAll ? "正在刷新全部账号" : summary(context.date))
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                    Color.clear.frame(width: 0, height: 0)
                }
                Spacer(minLength: 0)
                controls
            }
        }
        .font(.callout)
        .padding(.leading, 16).padding(.trailing, 10).frame(minHeight: 44)
    }

    @ViewBuilder private var controls: some View {
        Menu {
            Picker("排序", selection: Binding(get: { model.order }, set: { model.setOrder($0) })) {
                Text("正在使用的优先").tag(AccountOrder.added)
                Section("剩余最多") {
                    Text("5 小时额度").tag(AccountOrder.remainingFiveHours)
                    Text("每周额度").tag(AccountOrder.remainingWeek)
                    Text("每月额度").tag(AccountOrder.remainingMonth)
                }
                Section("最早重置") {
                    Text("5 小时额度").tag(AccountOrder.resetFiveHours)
                    Text("每周额度").tag(AccountOrder.resetWeek)
                    Text("每月额度").tag(AccountOrder.resetMonth)
                }
            }
            .pickerStyle(.inline).labelsHidden()
            Divider()
            Button("按当前额度重新排序") { model.setOrder(model.order) }.disabled(model.order == .added)
        } label: { Label("排序", systemImage: "arrow.up.arrow.down") }
            .quietIcon().help("排序").disabled(model.isEmpty)
        Button("全部刷新", systemImage: "arrow.clockwise") { model.refreshAll() }
            .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.primary).frame(width: 28, height: 28).help("全部刷新并重新排序").disabled(model.isRefreshingAll)
        Menu {
            Section("单独登录其他账号") {
                ForEach(model.connectedServices, id: \.self) { service in
                    Button(service.displayName) { model.requestAdd(service) }
                }
            }
            .disabled(model.isSigningIn)
            if model.hasIgnored {
                Divider()
                Button("恢复移除的账号") { model.restoreIgnored() }
            }
        } label: { Label("更多", systemImage: "ellipsis") }
            .quietIcon().help("更多")
    }

    private func summary(_ now: Date) -> String {
        let accounts = model.sections.flatMap(\.rows).map(\.state)
        guard !accounts.isEmpty else { return "" }
        let available = accounts.count { $0.availability(at: now) == .available }
        let latest = accounts.compactMap(\.snapshot?.sampledAt).max().map { "，\(AccountText.age(of: $0, at: now))更新" } ?? ""
        return "\(accounts.count) 个账号，\(available) 个可用\(latest)"
    }
}

private struct ServiceHeader: View {
    let service: AccountService

    var body: some View {
        HStack(spacing: 7) {
            ServiceIcon(service: service)
            Text(service.displayName).font(.headline)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// 使用本机已安装应用的图标，未安装时用通用符号。
private struct ServiceIcon: View {
    let service: AccountService

    var body: some View {
        if let path = Self.paths[service] {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
        } else {
            Image(systemName: "sparkles").foregroundStyle(.secondary).frame(width: 20, height: 20).accessibilityHidden(true)
        }
    }

    private static let paths: [AccountService: String] = {
        let names: [AccountService: [String]] = [.openAI: ["ChatGPT", "Codex"], .claude: ["Claude"], .cursor: ["Cursor", "Grok Build"], .gemini: ["Antigravity"]]
        return names.compactMapValues { names in
            names.map { "/Applications/\($0).app" }.first { FileManager.default.fileExists(atPath: $0) }
        }
    }()
}

/// 本机应用已登录但读不出额度。最常见的是等待用户授权。
private struct ConsentCard: View {
    let state: LocalClientState
    let model: AccountsModel
    let compact: Bool

    var body: some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Image(systemName: needsConsent ? "lock.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(needsConsent ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange)).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(needsConsent ? AccountText.join("允许读取 \(state.client.displayName)", "的额度") : AccountText.join(state.client.displayName, "已登录，但读不到额度")).fontWeight(.medium)
                Text(needsConsent ? "在系统提示中输入 Mac 登录密码并点“允许”。只需一次，以后自动更新。" : AccountText.failure(state.failure ?? .unreadable, service: state.client.service))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !compact { Spacer(minLength: 8) }
            if state.isReading { ProgressView().controlSize(.small) } else {
                Button(needsConsent ? "允许" : "重试") { model.allow(state.client) }.fixedSize()
            }
        }
        .padding(compact ? 8 : 14).card()
    }

    private var needsConsent: Bool { state.failure == .consentRequired }
}

extension View {
    func card() -> some View {
        background(Color.primary.opacity(0.035), in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1).allowsHitTesting(false) }
    }

    /// 与普通图标按钮外观一致的菜单。
    func quietIcon(size: CGFloat = 28) -> some View {
        labelStyle(.iconOnly).menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).frame(width: size, height: size)
    }
}
