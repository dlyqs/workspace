import SwiftUI
import WorkspaceCore

public struct AccountsView: View {
    @Bindable var model: AccountsModel

    public init(model: AccountsModel) { self.model = model }

    public var body: some View {
        VStack(spacing: 0) {
            toolbar.padding(.horizontal, 12).padding(.vertical, 8)
            if let message = model.message {
                HStack {
                    Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Spacer()
                    Button("关闭提示", systemImage: "xmark") { model.dismissMessage() }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }
                .padding(.horizontal, 12).padding(.bottom, 8)
            }
            if model.historyUnavailable {
                Label("无法写入额度历史，重启后不会保留。请检查磁盘空间", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.bottom, 8)
            }
            Divider()
            if model.isEmpty {
                ContentUnavailableView {
                    Label("还没有账号", systemImage: "person.crop.circle.badge.plus")
                } description: {
                    Text("登录后自动读取各周期用量和重置时间。")
                } actions: {
                    ForEach(model.connectedServices, id: \.self) { service in
                        Button("添加 \(service.displayName)") { model.requestAdd(service) }.disabled(model.isSigningIn)
                    }
                }
                .frame(maxHeight: .infinity)
                blocked.padding(12)
            } else {
                List {
                    ForEach(model.sections) { section in
                        Section(section.service.displayName) {
                            ForEach(section.rows) { AccountRow(row: $0, model: model) }
                        }
                    }
                    blocked.listRowSeparator(.hidden)
                }
                .listStyle(.inset)
            }
        }
        .confirmationDialog("登录将保存在文件中", isPresented: Binding(get: { model.confirmingSignIn != nil }, set: { if !$0 { model.confirmingSignIn = nil } }),
                            presenting: model.confirmingSignIn) { service in
            Button("继续登录") { model.add(service) }
        } message: { Text(AccountText.signInNotice($0) ?? "") }
        .confirmationDialog("解绑此账号？", isPresented: presence($model.removing), presenting: model.removing) { account in
            Button("解绑", role: .destructive) { model.remove(account.id) }
        } message: { _ in
            Text("将删除本机的额度历史，并登出本应用保存的独立登录。其他客户端不受影响。如需撤销官方授权，请到该服务的官网账号设置中操作。")
        }
        .confirmationDialog("清除额度历史？", isPresented: presence($model.clearing), presenting: model.clearing) { account in
            Button("清除", role: .destructive) { model.clearHistory(account.id) }
        } message: { _ in Text("只删除本机记录的用量变化，账号保持登录。") }
        .alert("账号别名", isPresented: presence($model.renaming), presenting: model.renaming) { account in
            TextField("别名", text: $model.draftAlias)
            Button("保存") { model.commitRename(account.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("留空则显示脱敏邮箱。") }
    }

    private var toolbar: some View {
        HStack {
            Picker("排序", selection: Binding(get: { model.order }, set: { model.setOrder($0) })) {
                Text("添加顺序").tag(AccountOrder.added)
                Divider()
                Text("5 小时剩余最多").tag(AccountOrder.remainingFiveHours)
                Text("每周剩余最多").tag(AccountOrder.remainingWeek)
                Text("每月剩余最多").tag(AccountOrder.remainingMonth)
                Divider()
                Text("5 小时最早恢复").tag(AccountOrder.resetFiveHours)
                Text("每周最早恢复").tag(AccountOrder.resetWeek)
                Text("每月最早恢复").tag(AccountOrder.resetMonth)
            }
            .fixedSize().disabled(model.isEmpty)
            Spacer()
            if model.isSigningIn {
                ProgressView().controlSize(.small)
                Text("请在浏览器中完成登录").foregroundStyle(.secondary).lineLimit(1)
                Button("取消登录") { model.cancelLogin() }
            } else {
                Button("全部刷新") { model.refreshAll() }.disabled(model.isEmpty)
                Menu("添加账号") {
                    ForEach(model.connectedServices, id: \.self) { service in
                        Button(service.displayName) { model.requestAdd(service) }
                    }
                }
                .fixedSize()
            }
        }
    }

    @ViewBuilder private var blocked: some View {
        if !model.blockedServices.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("尚未接通").font(.caption.weight(.medium))
                ForEach(model.blockedServices, id: \.self) { service in
                    Text("\(service.displayName)　\(AccountText.blockedReason(service) ?? "")").font(.caption)
                }
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
        }
    }

    private func presence(_ item: Binding<AccountState?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

private struct AccountRow: View {
    let row: AccountRowModel
    let model: AccountsModel

    var body: some View {
        // 每分钟更新倒计时。面板不可见时系统会停止该计时。
        TimelineView(.everyMinute) { context in
            let now = max(context.date, row.state.snapshot?.sampledAt ?? .distantPast)
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { heading; Spacer(minLength: 8); quotas(now); status(now).frame(width: 150, alignment: .leading); actions }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) { heading; Spacer(minLength: 8); actions }
                        HStack(spacing: 12) { quotas(now) }.padding(.leading, 22)
                        status(now).padding(.leading, 22)
                    }
                }
                if row.isExpanded { AccountDetail(row: row, now: now).padding(.leading, 22) }
            }
            .padding(.vertical, 4)
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .contextMenu { menuItems }
    }

    private var account: AccountState { row.state }
    private var name: String { account.record.alias ?? account.record.identity?.maskedEmail ?? "正在登录" }

    private var heading: some View {
        HStack(spacing: 6) {
            Button { model.toggle(row) } label: {
                Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right").frame(width: 16, height: 16).contentShape(.rect)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .accessibilityLabel(row.isExpanded ? "收起 \(name) 的详情" : "展开 \(name) 的详情")
            VStack(alignment: .leading, spacing: 1) {
                Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                let secondary = [account.record.alias == nil ? nil : account.record.identity?.maskedEmail, account.snapshot?.plan]
                    .compactMap { $0 }.joined(separator: " · ")
                if !secondary.isEmpty { Text(secondary).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(minWidth: 110, idealWidth: 160, alignment: .leading)
        }
    }

    private func quotas(_ now: Date) -> some View {
        let windows = account.snapshot?.sharedWindows ?? []
        let stale = account.isStale(at: now)
        return HStack(spacing: 12) {
            // 固定两列便于上下比较。某套餐没有该周期时留空，不显示为 0。
            ForEach(AccountText.columns(account.record.service), id: \.self) { period in
                Group {
                    if let window = windows.first(where: { $0.period == period }) { QuotaCell(window: window, now: now) }
                    else { Color.clear }
                }
                .frame(width: 140, height: 44)
            }
        }
        .opacity(stale ? 0.55 : 1)
    }

    @ViewBuilder private func status(_ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            switch account.status {
            case .signingIn: Text("正在登录").foregroundStyle(.secondary)
            case .signedOut, .identityMismatch:
                warning(AccountText.failure(account.status == .signedOut ? .signedOut : .identityChanged, service: account.record.service))
                Button("重新授权") { model.reauthorize(account) }.buttonStyle(.link).disabled(model.isSigningIn)
            case let .failed(failure): warning(AccountText.failure(failure, service: account.record.service))
            case .idle, .ready, .refreshing:
                switch account.availability(at: now) {
                case .available: Label("可用", systemImage: "checkmark.circle")
                case let .limited(until):
                    warning(until.map { "已用尽，\(AccountText.countdown(to: $0, from: now))恢复" } ?? "已受限，恢复时间未提供")
                case .unknown: Label(account.snapshot == nil ? "待刷新" : "数据已过期", systemImage: "clock").foregroundStyle(.secondary)
                }
            }
            if let sampled = account.snapshot?.sampledAt {
                Text("更新于 \(AccountText.time(sampled))").foregroundStyle(.secondary)
            }
        }
        .font(.caption)
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(2).help(text)
    }

    private var actions: some View {
        HStack(spacing: 4) {
            ZStack {
                if account.status.isBusy { ProgressView().controlSize(.small) } else {
                    Button("刷新", systemImage: "arrow.clockwise") { model.refresh(row.id) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("刷新 \(name)")
                }
            }
            .frame(width: 24, height: 24)
            Menu { menuItems } label: { Label("更多操作", systemImage: "ellipsis") }
                .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24, height: 24)
        }
    }

    @ViewBuilder private var menuItems: some View {
        Button("设置别名") { model.beginRename(account) }
        Button("重新授权") { model.reauthorize(account) }.disabled(model.isSigningIn)
        Button("清除额度历史") { model.clearing = account }
        Divider()
        Button("解绑账号", role: .destructive) { model.removing = account }.disabled(account.status == .signingIn)
    }
}

private struct QuotaCell: View {
    let window: QuotaWindow
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(AccountText.period(window.period)).foregroundStyle(.secondary)
                Spacer()
                Text("剩余 \(AccountText.remaining(window))").monospacedDigit()
            }
            ProgressView(value: window.remainingPercent ?? 0, total: 100).controlSize(.mini)
                .tint((window.remainingPercent ?? 100) < 10 ? .orange : .accentColor)
            Text(window.resetsAt.map { $0 > now ? "\(AccountText.countdown(to: $0, from: now))重置" : "已到重置时间，待复查" } ?? "未提供重置时间")
                .foregroundStyle(.secondary).lineLimit(1)
        }
        .font(.caption)
        .help(window.resetsAt.map { "\(AccountText.time($0)) 重置，\(AccountText.countdown(to: $0, from: now))" } ?? "未提供重置时间")
        .accessibilityElement(children: .combine)
    }
}

private struct AccountDetail: View {
    let row: AccountRowModel
    let now: Date

    var body: some View {
        let snapshot = row.state.snapshot
        VStack(alignment: .leading, spacing: 8) {
            if let snapshot {
                ViewThatFits(in: .horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                        ForEach(snapshot.windows) { window in
                            GridRow {
                                Text(title(window, snapshot))
                                Text(used(window)).monospacedDigit()
                                Text(reset(window))
                                sparkline(window)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(snapshot.windows) { window in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(title(window, snapshot))，\(used(window))").monospacedDigit()
                                Text(reset(window)).foregroundStyle(.secondary)
                                sparkline(window)
                            }
                        }
                    }
                }
                ForEach(facts(snapshot), id: \.self) { Text($0) }
            } else { Text("尚未取得额度") }
            let missing = AccountText.missingFields(row.state.record.service)
            if !missing.isEmpty { Text("当前渠道未提供：\(missing.joined(separator: "、"))").foregroundStyle(.secondary) }
        }
        .font(.caption)
    }

    private func title(_ window: QuotaWindow, _ snapshot: QuotaSnapshot) -> String {
        let pool = window.poolID == snapshot.sharedPoolID ? "共享额度" : window.poolName ?? window.poolID
        return "\(pool) · \(AccountText.period(window.period))"
    }

    private func used(_ window: QuotaWindow) -> String { "已用 \(AccountText.percent(window.usedPercent))" }

    private func reset(_ window: QuotaWindow) -> String {
        window.resetsAt.map { "\(AccountText.time($0)) 重置（\(AccountText.countdown(to: $0, from: now))）" } ?? "未提供重置时间"
    }

    private func sparkline(_ window: QuotaWindow) -> some View {
        Sparkline(samples: row.history.filter { $0.windowID == window.id })
    }

    private func facts(_ snapshot: QuotaSnapshot) -> [String] {
        var result: [String] = []
        if let credits = snapshot.credits {
            result.append(credits.unlimited ? "点数不限量" : "点数余额 \(credits.balance ?? "未提供")")
        }
        if let reset = snapshot.resetCredits {
            let expiry = reset.expirations.first.map { "，最早于 \(AccountText.time($0)) 到期" } ?? ""
            result.append("可用重置权益 \(reset.availableCount) 次\(reset.availableCount > 0 ? expiry : "")")
        }
        if let spending = snapshot.spending {
            let reset = spending.resetsAt.map { "，\(AccountText.time($0)) 重置" } ?? ""
            result.append("额外用量 \(spending.used ?? "未提供")，上限 \(spending.limit ?? "未提供")\(reset)")
        }
        return result
    }
}

/// 已用百分比的变化。两次采样之间保持前值，不插值推断。
private struct Sparkline: View {
    let samples: [QuotaSample]

    var body: some View {
        let points = samples.compactMap { sample in sample.usedPercent.map { (sample.sampledAt.timeIntervalSince1970, min(max($0, 0), 100)) } }
        if let first = points.first, let last = points.last, last.0 > first.0 {
            Canvas { context, size in
                func position(_ point: (Double, Double)) -> CGPoint {
                    CGPoint(x: (point.0 - first.0) / (last.0 - first.0) * size.width, y: 1 + (1 - point.1 / 100) * (size.height - 2))
                }
                var path = Path()
                path.move(to: position(first))
                for (previous, point) in zip(points, points.dropFirst()) {
                    path.addLine(to: position((point.0, previous.1)))
                    path.addLine(to: position(point))
                }
                context.stroke(path, with: .color(.accentColor), lineWidth: 1)
            }
            .frame(width: 120, height: 18)
            .help("自 \(AccountText.time(samples[0].sampledAt)) 起的已用变化")
            .accessibilityLabel("用量变化，共 \(points.count) 次记录")
        }
    }
}
