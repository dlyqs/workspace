import AppKit

// 值为 AppKit 在当前外观下解析的 sRGB 分量。按绘制顺序在同一色彩空间合成。
func rgb(_ color: NSColor) -> [CGFloat] {
    let c = color.usingColorSpace(.sRGB)!
    return [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent]
}

func composite(_ color: NSColor, over background: [CGFloat]) -> [CGFloat] {
    let foreground = rgb(color)
    return (0..<3).map { foreground[$0] * foreground[3] + background[$0] * (1 - foreground[3]) }
}

func luminance(_ color: [CGFloat]) -> CGFloat {
    zip(color, [0.2126, 0.7152, 0.0722] as [CGFloat]).map { v, w in
        (v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)) * w
    }.reduce(0, +)
}

for name in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
    NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
        let accent = NSColor.controlAccentColor
        let paper = rgb(.textBackgroundColor), pane = rgb(.windowBackgroundColor)
        let sidebar = composite(accent.withAlphaComponent(0.035), over: pane)
        let selected = composite(accent.withAlphaComponent(0.12), over: sidebar)
        let choice = composite(accent.withAlphaComponent(0.16), over: pane)
        let contexts = [
            ("文本", paper), ("窗口", pane), ("启动页", composite(accent.withAlphaComponent(0.07), over: paper)),
            ("侧栏", selected), ("切换器", choice), ("实底", rgb(.controlBackgroundColor)),
            ("新增", composite(.systemGreen.withAlphaComponent(0.16), over: paper)),
            ("移除", composite(.systemRed.withAlphaComponent(0.16), over: paper))
        ]
        func ratio(_ color: NSColor, _ background: [CGFloat]) -> CGFloat {
            let a = luminance(composite(color, over: background)), b = luminance(background)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        print(name.rawValue)
        for (title, background) in contexts {
            let text = ratio(.labelColor, background)
            let detail = ratio(.labelColor.withAlphaComponent(0.8), background)
            print(String(format: "%@ %.2f %.2f", title, text, detail))
            precondition(min(text, detail) >= 4.5)
        }
        let focus = [paper, rgb(.controlBackgroundColor), pane].map { ratio(accent, $0) }.min()!
        let icons = [ratio(.systemRed, pane), ratio(.systemRed, paper),
                     ratio(.secondaryLabelColor, pane), ratio(.secondaryLabelColor, sidebar),
                     ratio(.labelColor, selected)].min()!
        print(String(format: "图标 %.2f", icons))
        print(String(format: "焦点 %.2f", focus))
        precondition(icons >= 3 && focus >= 3)
    }
}
