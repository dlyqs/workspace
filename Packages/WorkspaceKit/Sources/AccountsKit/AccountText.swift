import Foundation
import WorkspaceCore

/// 账号界面的文案与时间格式。时间按 UTC 存储，只在这里换算为本地显示。
public enum AccountText {
    public static func period(_ period: QuotaWindow.Period) -> String {
        switch period {
        case .fiveHours: "5 小时"
        case .week: "每周"
        case .month: "每月"
        case let .minutes(value) where value % 1440 == 0: "\(value / 1440) 天"
        case let .minutes(value) where value % 60 == 0: "\(value / 60) 小时"
        case let .minutes(value): "\(value) 分钟"
        case .unknown: "周期未提供"
        }
    }

    public static func percent(_ value: Double?) -> String {
        guard let value else { return "未提供" }
        // 接近用尽时不进位成整数，避免把 99.6% 显示为已满。
        let rounded = value < 100 ? min(value.rounded(), 99) : value.rounded()
        return "\(Int(rounded))%"
    }

    /// 剩余百分比。与已用百分比互补，确保两处显示相加为 100。
    public static func remaining(_ window: QuotaWindow) -> String {
        guard let used = window.usedPercent else { return "未提供" }
        let shown = used < 100 ? min(max(used, 0).rounded(), 99) : 100
        return "\(Int(100 - shown))%"
    }

    public static func time(_ date: Date, timeZone: TimeZone = .current, locale: Locale = Locale(identifier: "zh_CN")) -> String {
        var style = Date.FormatStyle(locale: locale, timeZone: timeZone)
        style = style.month(.defaultDigits).day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        return date.formatted(style)
    }

    /// 按实际经过的时间计算，不受夏令时切换影响。
    public static func countdown(to date: Date, from now: Date) -> String {
        let minutes = Int((date.timeIntervalSince(now) / 60).rounded(.up))
        switch minutes {
        case ...0: return "待复查"
        case ..<60: return "\(minutes) 分钟后"
        case ..<1440: return minutes % 60 == 0 ? "\(minutes / 60) 小时后" : "\(minutes / 60) 小时 \(minutes % 60) 分后"
        default:
            let hours = minutes % 1440 / 60
            return hours == 0 ? "\(minutes / 1440) 天后" : "\(minutes / 1440) 天 \(hours) 小时后"
        }
    }

    public static func failure(_ failure: AccountFailure, service: AccountService) -> String {
        let client = switch service {
        case .openAI: "Codex CLI"
        case .claude: "Claude Code"
        case .cursor: "Grok Build CLI"
        case .gemini: "Antigravity 命令行（agy）"
        }
        return switch failure {
        case .clientNotFound: "未找到 \(client)，请先安装官方客户端"
        case .clientOutdated: "\(client) 版本过旧，请更新后重试"
        case .isolationViolated: "\(client) 未使用独立目录，已停止"
        case .plaintextCredential: "\(client) 未把登录存入钥匙串，已停止"
        case .signedOut: "登录已失效"
        case .identityChanged: "登录的不是原来的账号，已停止更新"
        case .duplicateAccount: "该账号已在列表中。如需添加另一个，请先在浏览器中切换登录"
        case .unsupportedAccount: "该登录方式或套餐不提供订阅额度"
        case .accessDenied: "服务拒绝访问，请检查账号权限"
        case .rateLimited: "请求过于频繁，稍后自动重试"
        case .network: "暂时无法取得额度，请检查网络"
        case .noResponse: "\(client) 没有响应，请重试"
        case .unreadable: "返回内容无法识别，请更新 \(client) 后重试"
        case .loginFailed: "登录没有完成，请重试"
        case .loginTimedOut: "等待登录超时，请重试"
        case .loginInProgress: "已有登录正在进行，请先完成或取消"
        case .untrustedLoginURL: "登录地址不属于 \(service.displayName)，已停止"
        case .serviceUnavailable: "\(service.displayName) 尚未接通"
        case .consentRequired: "读取 \(service.displayName) 应用的登录需要你允许一次"
        case .waitingForClient: "登录待续期，打开 \(service.displayName) 应用后自动更新"
        }
    }

    /// 没有给出可用重置的原因。原因代码由服务定义，不认识的统一说明为暂时读不到。
    static func resetsUnavailable(_ reason: String) -> String {
        switch reason {
        case "no_grant": "暂无"
        case "tier", "seat": "当前套餐不提供"
        case "tenure": "账号使用时长未达条件"
        case "cli_version", "surface", "mobile": "仅在 Claude 官方界面显示"
        case "claude_code": "在 Claude 应用中登录后可见"
        default: "暂时读不到"
        }
    }

    static func displayName(_ account: AccountState) -> String {
        account.record.alias ?? account.record.identity?.maskedEmail ?? account.record.service.displayName
    }

    static func lastSuccess(_ account: AccountState, at now: Date) -> String {
        guard let sampled = account.snapshot?.sampledAt else { return "尚未成功读取额度" }
        return "上次成功更新于" + moment(sampled, from: now)
    }

    static func removalNotice(_ account: AccountState) -> String {
        let history = "将删除本机的额度历史\(account.record.ownsLogin ? "，并登出本应用为它单独保存的登录" : "")。"
        guard let client = account.clients.first else { return history + "其他应用中的登录不受影响。" }
        return history + join(client.displayName, "中的登录不受影响，但不会再自动加入，可从右上角“更多”中恢复。")
    }

    /// 登录前需要用户知情的凭据存储方式。
    public static func signInNotice(_ service: AccountService) -> String? {
        guard service == .cursor else { return nil }
        return "Cursor 账号通过官方 Grok Build CLI 登录。它不使用钥匙串，会把登录保存在本应用数据目录的文件中，仅当前系统用户可读。解绑时会删除。"
    }

    /// 拼接名称与中文。名称以西文结尾时补一个空格。
    static func join(_ name: String, _ text: String) -> String { name.last?.isASCII == true ? "\(name) \(text)" : name + text }

    /// 套餐的显示名称。不认识的名称原样显示，不猜测含义。
    public static func plan(_ raw: String) -> String {
        switch raw.lowercased() {
        case "prolite": return "Pro Lite"
        case "free_workspace": return "Free"
        default:
            let words = raw.replacingOccurrences(of: "_", with: " ").split(separator: " ")
            return words.map { word in
                // `5x` 这类倍数保持小写，已有大写的名称不改动。
                word.first?.isLowercase == true ? word.prefix(1).uppercased() + word.dropFirst() : String(word)
            }.joined(separator: " ")
        }
    }

    /// 近期时间用“今天”“周日”等说法，更远的用日期。
    public static func moment(_ date: Date, from now: Date, calendar: Calendar = .current, locale: Locale = Locale(identifier: "zh_CN")) -> String {
        let clock = date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return "今天 \(clock)"
        case 1: return "明天 \(clock)"
        case -1: return "昨天 \(clock)"
        case 2...6: return date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.abbreviated)) + " \(clock)"
        default: return time(date, timeZone: calendar.timeZone, locale: locale)
        }
    }

    /// 距上次更新的时间。
    public static func age(of date: Date, at now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        switch minutes {
        case ..<1: return "刚刚"
        case ..<60: return "\(minutes) 分钟前"
        case ..<1440: return "\(minutes / 60) 小时前"
        default: return "\(minutes / 1440) 天前"
        }
    }

    /// 点数余额。服务可能返回 `0E-10` 这类写法，统一成普通小数。
    public static func amount(_ raw: String) -> String {
        guard let value = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")) else { return raw }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }

    /// 官网可见但当前渠道没有给出的字段，如实列出。
    public static func missingFields(_ service: AccountService) -> [String] {
        switch service {
        case .openAI: ["订阅续费日", "充值余额到期日"]
        case .claude: ["订阅续费日", "预付余额及到期日", "额外用量重置日"]
        case .cursor: ["订阅续费日", "预付余额", "旧套餐两个额度池的明细"]
        case .gemini: ["套餐名称", "AI 点数"]
        }
    }
}
