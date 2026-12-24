import SwiftUI
import WorkspaceCore

struct AccountCard: View {
    let row: AccountRowModel
    let model: AccountsModel

    var body: some View {
        // 每分钟更新倒计时。面板不可见时系统会停止该计时。
        TimelineView(.everyMinute) { context in
            let now = max(context.date, row.state.snapshot?.sampledAt ?? .distantPast)
            VStack(alignment: .leading, spacing: 14) {
                header(now)
                if let snapshot = account.snapshot {
                    quotas(snapshot, now)
                    models(snapshot, now)
                    extras(snapshot, now)
                }
                footer(now)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .card()
        .contextMenu { menuItems }
        .accessibilityElement(children: .contain).accessibilityLabel(name)
    }

    private var account: AccountState { row.state }
    private var name: String { account.record.alias ?? account.record.identity?.maskedEmail ?? "正在登录" }

    // MARK: 标题

    private func header(_ now: Date) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(name)
                    if let plan = account.snapshot?.plan {
                        Text(AccountText.plan(plan)).font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 5)).fixedSize()
                    }
                }
                HStack(spacing: 5) {
                    if !account.clients.isEmpty { Circle().fill(.green).frame(width: 6, height: 6).accessibilityHidden(true) }
                    Text(origin(now)).lineLimit(1).truncationMode(.middle)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                if account.status.isBusy { ProgressView().controlSize(.small).frame(width: 24, height: 24).accessibilityLabel("正在刷新") } else if !account.isDormant {
                    Button("刷新", systemImage: "arrow.clockwise") { model.refresh(row.id) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.primary).frame(width: 24, height: 24).help("刷新 \(name)")
                }
                Menu { menuItems } label: { Label("\(name) 的更多操作", systemImage: "ellipsis") }
                    .quietIcon(size: 24).help("更多操作")
                    .popover(isPresented: Binding(get: { row.showsTrend }, set: { model.setTrend($0, for: row) }), arrowEdge: .bottom) { TrendView(row: row) }
            }
            .padding(.top, -3).padding(.trailing, -5)
        }
    }

    /// 账号在哪里登录、所属团队，以及有别名时的邮箱。
    private func origin(_ now: Date) -> String {
        let email = account.record.alias == nil ? nil : account.record.identity?.maskedEmail
        let place = account.clients.isEmpty ? (account.record.ownsLogin ? "在 Workspace 中登录" : "当前未登录")
            : AccountText.join(account.clients.map(\.displayName).joined(separator: "、"), "登录中")
        return [place, account.record.identity?.workspaceName, email].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: 额度

    @ViewBuilder private func quotas(_ snapshot: QuotaSnapshot, _ now: Date) -> some View {
        let windows = snapshot.sharedWindows
        if !windows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                // 额度只限一部分模型时写明是哪些。
                if let name = windows[0].poolName { Text(name).font(.caption.weight(.medium)) }
                HStack(alignment: .top, spacing: 20) { ForEach(windows) { QuotaMeter(window: $0, now: now) } }
            }
        }
    }

    @ViewBuilder private func models(_ snapshot: QuotaSnapshot, _ now: Date) -> some View {
        let windows = snapshot.windows.filter { $0.poolID != snapshot.sharedPoolID }
        if !windows.isEmpty {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                ForEach(windows) { window in
                    GridRow {
                        Text("\(window.poolName ?? window.poolID) · \(AccountText.period(window.period))").foregroundStyle(.secondary).lineLimit(1)
                        Meter(remaining: window.remainingPercent, height: 4)
                        Text(AccountText.remaining(window)).monospacedDigit().foregroundStyle(Tone(window.remainingPercent).text)
                            .gridColumnAlignment(.trailing)
                    }
                    .help(QuotaMeter.tooltip(window, now))
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.caption)
        }
    }

    @ViewBuilder private func extras(_ snapshot: QuotaSnapshot, _ now: Date) -> some View {
        if let resets = snapshot.resetCredits, resets.availableCount > 0 { ResetCreditsView(credits: resets, now: now) }
        let noResets = snapshot.resetCredits.map { _ in "暂无" } ?? snapshot.resetCreditsUnavailable.map(AccountText.resetsUnavailable)
        let hidesResets = (snapshot.resetCredits?.availableCount ?? 0) > 0 || noResets == nil
        if !hidesResets || snapshot.credits != nil || snapshot.spending != nil {
            VStack(spacing: 6) {
                if !hidesResets, let noResets { fact("可用重置", noResets) }
                if let credits = snapshot.credits {
                    fact("点数余额", credits.unlimited ? "不限量" : credits.balance.map(AccountText.amount) ?? "未提供")
                }
                if let spending = snapshot.spending {
                    fact("额外用量", [spending.used ?? "未提供", spending.limit].compactMap { $0 }.joined(separator: " / "))
                        .help(spending.resetsAt.map { "\(AccountText.time($0)) 重置" } ?? "")
                }
            }
        }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        HStack { Text(title).foregroundStyle(.secondary); Spacer(minLength: 8); Text(value).monospacedDigit().lineLimit(1) }
            .font(.caption).accessibilityElement(children: .combine)
    }

    // MARK: 状态

    /// 正常时不显示。只说明为什么数据不是最新，以及怎么恢复。
    @ViewBuilder private func footer(_ now: Date) -> some View {
        switch account.status {
        case .signingIn: EmptyView()
        case .signedOut: warning(.signedOut, now) { Button("重新登录") { model.reauthorize(account) }.disabled(model.isSigningIn) }
        case .identityMismatch: warning(.identityChanged, now) { Button("重新登录") { model.reauthorize(account) }.disabled(model.isSigningIn) }
        case let .failed(failure):
            warning(failure, now) { if let client = account.consentClient { Button("允许") { model.allow(client) } } }
        case .idle, .ready, .refreshing:
            if let snapshot = account.snapshot {
                if account.isStale(at: now) { note("数据截至\(AccountText.moment(snapshot.sampledAt, from: now))\(account.isDormant ? "，再次登录后更新" : "")") }
                else if case .limited(until: nil) = account.availability(at: now) { note("额度已受限，恢复时间未提供") }
            } else if account.status == .refreshing { note("正在读取额度") } else { note("尚未取得额度") }
        }
    }

    private func note(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary) }

    private func warning(_ failure: AccountFailure, _ now: Date, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("注意")
            VStack(alignment: .leading, spacing: 1) {
                Text(AccountText.failure(failure, service: account.record.service)).fixedSize(horizontal: false, vertical: true)
                if let sampled = account.snapshot?.sampledAt { Text("数据截至\(AccountText.moment(sampled, from: now))").foregroundStyle(.secondary) }
            }
            Spacer(minLength: 4)
            action().controlSize(.small)
        }
        .font(.caption)
    }

    @ViewBuilder private var menuItems: some View {
        Button("用量趋势") { model.setTrend(true, for: row) }
        Button("设置别名") { model.beginRename(account) }
        Divider()
        // 单独登录后，本机应用换到别的账号时仍能刷新这一个。
        if model.connectedServices.contains(account.record.service) {
            Button(account.record.ownsLogin ? "重新登录" : "单独登录以保持更新") { model.reauthorize(account) }.disabled(model.isSigningIn)
        }
        Button("清除额度历史") { model.clearing = account }
        Divider()
        Button("移除账号", role: .destructive) { model.removing = account }.disabled(account.status == .signingIn)
    }
}

/// 剩余量的三档提示。颜色之外始终有数字，不单靠颜色表达。
struct Tone {
    let remaining: Double?
    init(_ remaining: Double?) { self.remaining = remaining }

    var fill: Color {
        switch remaining {
        case .some(..<10): .red
        case .some(..<25): .orange
        default: .primary.opacity(0.78)
        }
    }
    var text: Color { remaining.map { $0 < 10 } == true ? .red : .primary }
}

struct Meter: View {
    let remaining: Double?
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geometry in
            let share = (remaining ?? 0) / 100
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.09))
                // 只剩一点时也保留可见的圆头，用尽时完全为空。
                if share > 0 { Capsule().fill(Tone(remaining).fill).frame(width: max(height, geometry.size.width * share)) }
            }
        }
        .frame(height: height).accessibilityHidden(true)
    }
}

private struct QuotaMeter: View {
    let window: QuotaWindow
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(AccountText.period(window.period)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                if hasReset {
                    Text("应已重置").font(.callout.weight(.medium))
                    // 占位，使基线与旁边的数字对齐。
                    Text(verbatim: "\u{200B}").font(.system(size: 20, weight: .semibold, design: .rounded)).padding(.leading, -4).accessibilityHidden(true)
                } else {
                    if window.usedPercent != nil { Text("剩余").font(.caption).foregroundStyle(.secondary) }
                    Text(AccountText.remaining(window)).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(Tone(window.remainingPercent).text)
                }
            }
            .frame(height: 24, alignment: .bottom)
            Meter(remaining: hasReset ? 100 : window.remainingPercent).opacity(hasReset ? 0.35 : 1)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { Text(countdown); Spacer(minLength: 6); Text(moment) }
                Text(countdown)
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .help(Self.tooltip(window, now))
        .accessibilityElement(children: .combine)
    }

    private var hasReset: Bool { window.resetsAt.map { $0 <= now } ?? false }
    private var countdown: String {
        guard let reset = window.resetsAt else { return window.usedPercent == 0 ? "使用后开始计时" : "重置时间未提供" }
        return hasReset ? "\(AccountText.moment(reset, from: now)) 重置" : "\(AccountText.countdown(to: reset, from: now))重置"
    }
    private var moment: String { hasReset ? "" : window.resetsAt.map { AccountText.moment($0, from: now) } ?? "" }

    static func tooltip(_ window: QuotaWindow, _ now: Date) -> String {
        let used = "已用 \(AccountText.percent(window.usedPercent))"
        return window.resetsAt.map { "\(used)，\(AccountText.time($0)) 重置" } ?? "\(used)，重置时间未提供"
    }
}

/// 可用重置及每一次的到期时间。临近到期而未使用会作废，因此始终展开显示。
private struct ResetCreditsView: View {
    let credits: ResetCredits
    let now: Date

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) { title; Spacer(minLength: 0); expirations(.trailing) }
            VStack(alignment: .leading, spacing: 5) { title; expirations(.leading).padding(.leading, 21) }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "arrow.counterclockwise").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 15)
            Text("可用重置 \(credits.availableCount) 次").font(.callout.weight(.medium)).monospacedDigit().fixedSize()
        }
    }

    private func expirations(_ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            ForEach(Array(credits.expirations.enumerated()), id: \.offset) { _, date in
                let isSoon = date.timeIntervalSince(now) < 2 * 86400
                Text(date > now ? "\(AccountText.countdown(to: date, from: now))到期 · \(AccountText.moment(date, from: now))" : "已到期")
                    .foregroundStyle(isSoon ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)).fontWeight(isSoon ? .medium : .regular)
            }
        }
        .font(.caption).monospacedDigit().fixedSize()
    }
}
