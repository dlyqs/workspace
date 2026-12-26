import AppKit
import GitKit
import SwiftUI

struct HistoryButtons: View {
    let model: ProjectWindowModel

    var body: some View {
        HStack(spacing: 4) {
            Button("后退到上一位置", systemImage: "chevron.left", action: model.goBack)
                .help("后退到上一位置（⌘[）").disabled(!model.canGoBack)
            Button("前进到下一位置", systemImage: "chevron.right", action: model.goForward)
                .help("前进到下一位置（⌘]）").disabled(!model.canGoForward)
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless).fixedSize()
    }
}

struct FilePath: View {
    let model: ProjectWindowModel
    let path: String
    let title: String

    private var parents: [String] {
        let root = model.session.path
        guard let name = ProjectFiles.relative(path, in: root) else { return [] }
        var paths = [root]
        for part in name.split(separator: "/").dropLast() {
            paths.append((paths.last! as NSString).appendingPathComponent(String(part)))
        }
        return paths
    }

    var body: some View {
        let paths = parents
        HStack(spacing: 4) {
            if !paths.isEmpty {
                Menu {
                    ForEach(paths.reversed(), id: \.self) { path in
                        Button((path as NSString).lastPathComponent) { model.locate(path) }
                    }
                } label: { Label("定位上级目录", systemImage: "folder") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("在目录树中定位上级目录")
            }
            ViewThatFits(in: .horizontal) {
                if (2...6).contains(paths.count) {
                    HStack(spacing: 4) {
                        ForEach(paths.dropFirst(), id: \.self) { path in
                            Button((path as NSString).lastPathComponent) { model.locate(path) }
                                .buttonStyle(.plain).foregroundStyle(.secondary).help(path)
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        }
                        Text((path as NSString).lastPathComponent)
                    }.fixedSize()
                }
                Text(title).lineLimit(1).truncationMode(.head)
            }
        }
        .help(path)
        .contextMenu { FileActions(model: model, path: path) }
    }
}

struct PathCommands: View {
    let path: String
    let model: ProjectWindowModel

    var body: some View {
        Button("拷贝路径") { copy(path) }
        if let relative = ProjectFiles.relative(path, in: model.session.path) {
            Button("拷贝相对路径") { copy(relative) }
            if let viewer = model.viewer, path == viewer.path, case .text = viewer.state {
                Button("拷贝路径与行号") { copy("\(relative):\(viewer.currentLine)") }
            }
        }
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

struct FileActions: View {
    let model: ProjectWindowModel
    let path: String

    var body: some View {
        let changes = model.fileChanges
        if !changes.isEmpty {
            ForEach(changes) { change in
                Button("查看变更 · " + GitText.name(change.area)) { model.review(change) }
            }
            Divider()
        }
        PathCommands(path: path, model: model)
        Divider()
        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        Button("用默认程序打开") { model.openExternally(path) }
    }
}
