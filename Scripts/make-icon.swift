// 绘制应用图标。修改图形后重新生成：swift Scripts/make-icon.swift Assets/AppIcon.icns
// 第二个参数可另存一张 1024 像素的 PNG 供预览。
import AppKit
import SwiftUI

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// 连续曲率的圆角，与系统图标一致。
func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

func fill(_ context: CGContext, _ path: CGPath, _ top: CGColor, _ bottom: CGColor) {
    let box = path.boundingBox
    context.saveGState()
    context.addPath(path)
    context.clip()
    context.drawLinearGradient(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [top, bottom] as CFArray, locations: [0, 1])!,
                               start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.minY), options: [])
    context.restoreGState()
}

/// 以 1024 为基准绘制：石墨底，三块平铺的窗口，其中一块亮起，表示当前所在。
func render(_ pixels: Int) -> CGImage {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let body = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 186)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10 * CGFloat(pixels) / 1024), blur: 24 * CGFloat(pixels) / 1024, color: color(0x000000, 0.3))
    context.addPath(body)
    context.setFillColor(color(0x17181B))
    context.fillPath()
    context.restoreGState()
    fill(context, body, color(0x34363C), color(0x121316))
    // 边缘的一道细高光。
    context.saveGState()
    context.addPath(body)
    context.clip()
    context.addPath(body)
    context.setLineWidth(5)
    context.setStrokeColor(color(0xFFFFFF, 0.13))
    context.strokePath()
    context.restoreGState()

    let gap: CGFloat = 30, radius: CGFloat = 46
    let area = CGRect(x: 292, y: 292, width: 440, height: 440), half = (area.width - gap) / 2
    let right = area.minX + half + gap, short = (area.height - gap) * 0.42
    fill(context, rounded(CGRect(x: area.minX, y: area.minY, width: half, height: area.height), radius), color(0xFFFFFF), color(0xDCDDE1))
    fill(context, rounded(CGRect(x: right, y: area.maxY - short, width: half, height: short), radius), color(0x7C7F88), color(0x6B6E77))
    fill(context, rounded(CGRect(x: right, y: area.minY, width: half, height: area.height - gap - short), radius), color(0x54575F), color(0x44474E))
    return context.makeImage()!
}

func write(_ image: CGImage, to url: URL) throws {
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url)
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else { print("用法：swift Scripts/make-icon.swift 输出.icns [预览.png]"); exit(2) }
let output = URL(fileURLWithPath: arguments[1])
let set = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
// 不提供 16 与 32 像素的图。macOS 26 起会给这两档垫上浅色底板，缺少时由系统从大图缩小，反而正常。
for size in [32, 128, 256, 512] {
    if size > 32 { try write(render(size), to: set.appendingPathComponent("icon_\(size)x\(size).png")) }
    try write(render(size * 2), to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", output.path]
try tool.run()
tool.waitUntilExit()
guard tool.terminationStatus == 0 else { print("iconutil 失败"); exit(1) }
if arguments.count > 2 { try write(render(1024), to: URL(fileURLWithPath: arguments[2])) }
