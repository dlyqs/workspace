import SwiftUI
import WorkspaceCore

/// 用量趋势，以及当前渠道没有给出的字段。
struct TrendView: View {
    let row: AccountRowModel

    var body: some View {
        let windows = row.state.snapshot?.windows ?? []
        VStack(alignment: .leading, spacing: 16) {
            Text("用量趋势").font(.headline)
            if windows.isEmpty { Text("尚未取得额度").foregroundStyle(.secondary) }
            ForEach(windows) { window in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text([window.poolID == row.state.snapshot?.sharedPoolID ? nil : window.poolName, AccountText.period(window.period)]
                            .compactMap { $0 }.joined(separator: " · "))
                        Spacer()
                        Text("已用 \(AccountText.percent(window.usedPercent))").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    TrendChart(samples: row.history.filter { $0.windowID == window.id })
                }
            }
            let missing = AccountText.missingFields(row.state.record.service)
            if !missing.isEmpty {
                Text("暂时读不到：\(missing.joined(separator: "、"))").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16).frame(width: 300, alignment: .leading)
    }
}

/// 已用百分比的变化。两次采样之间保持前值，不插值推断。
private struct TrendChart: View {
    let samples: [QuotaSample]

    var body: some View {
        let points = samples.compactMap { sample in sample.usedPercent.map { (sample.sampledAt.timeIntervalSince1970, min(max($0, 0), 100)) } }
        if let first = points.first, let last = points.last, last.0 > first.0 {
            VStack(spacing: 4) {
                Canvas { context, size in
                    func position(_ point: (Double, Double)) -> CGPoint {
                        CGPoint(x: (point.0 - first.0) / (last.0 - first.0) * size.width, y: 1 + (1 - point.1 / 100) * (size.height - 2))
                    }
                    var line = Path()
                    line.move(to: position(first))
                    for (previous, point) in zip(points, points.dropFirst()) {
                        line.addLine(to: position((point.0, previous.1)))
                        line.addLine(to: position(point))
                    }
                    var area = line
                    area.addLine(to: CGPoint(x: size.width, y: size.height))
                    area.addLine(to: CGPoint(x: 0, y: size.height))
                    area.closeSubpath()
                    context.fill(area, with: .color(.primary.opacity(0.08)))
                    context.stroke(line, with: .color(.primary.opacity(0.7)), lineWidth: 1.5)
                }
                .frame(height: 44)
                HStack { Text(AccountText.time(samples[0].sampledAt)); Spacer(); Text(AccountText.time(samples[samples.count - 1].sampledAt)) }
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("用量变化，共 \(points.count) 次记录，从已用 \(AccountText.percent(first.1)) 到 \(AccountText.percent(last.1))")
        } else {
            Text("记录还不够，用量变化后显示").font(.caption).foregroundStyle(.secondary)
        }
    }
}
