import AppKit
import ProjectKit
import SwiftUI
import WorkbenchKit

extension Launcher {
    /// 列表只读持久化记录。收到用户操作之后才解析路径、开会话。
    func installNavigation() {
        let desk = workbench()
        desk.makeStart = { [weak self] in
            guard let self else { return NSView() }
            let host = NSHostingView(rootView: StartView(model: StartModel(launcher: self)))
            host.sizingOptions = []
            return host
        }
        desk.projectBadge = { [weak desk] id in desk.flatMap { Self.projectBadge(id, in: $0) } }
        desk.openChanges = { [weak self] in self?.openChanges($0) }
        desk.openFolder = { [weak self] in self?.perform(.chooseFolder, inNewTab: true) }
    }

    func openFromStart(_ path: String) -> Bool {
        projects.open(path, inNewTab: true)
    }
}

@MainActor @Observable
final class StartModel {
    let launcher: Launcher
    var missing: String?
    init(launcher: Launcher) { self.launcher = launcher }

    @discardableResult func open(_ path: String) -> Bool {
        let opened = launcher.openFromStart(path)
        missing = opened ? nil : (path as NSString).lastPathComponent
        return opened
    }
}

private struct StartView: View {
    let model: StartModel
    private var launcher: Launcher { model.launcher }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 600 || proxy.size.height < 244
            ScrollView {
                HStack(alignment: .top, spacing: compact ? 16 : 56) {
                    VStack(alignment: .leading, spacing: compact ? 10 : 16) {
                        if !compact {
                            Image(systemName: "square.stack.3d.up.fill").font(.system(size: 34))
                                .symbolRenderingMode(.hierarchical).foregroundStyle(.tint).accessibilityHidden(true)
                        }
                        Text("开始工作").font(.system(size: compact ? 22 : 28, weight: .bold))
                        Text("拖入项目文件夹，或直接在下方终端输入命令。")
                            .foregroundStyle(Color.primary.opacity(0.82)).fixedSize(horizontal: false, vertical: true)
                        Button { launcher.perform(.chooseFolder, inNewTab: true) } label: {
                            Label("打开项目…   ⌘O", systemImage: "folder").padding(.horizontal, 4)
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                        if let name = model.missing {
                            Text("无法打开「\(name)」。请检查权限或重新选择位置。")
                                .foregroundStyle(Color.primary.opacity(0.82)).fixedSize(horizontal: false, vertical: true)
                            Button("重新定位…") { launcher.perform(.chooseFolder, inNewTab: true) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    let recent = launcher.projects.library.records
                    if !recent.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("最近项目").font(.headline)
                                Spacer()
                                if recent.count > 3 {
                                    Button("显示全部") { launcher.workbench().search(nil) }.buttonStyle(.link)
                                }
                            }
                            ForEach(recent.prefix(3)) { item in
                                Button { model.open(item.path) } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "folder.fill").foregroundStyle(.tint)
                                            .frame(width: 34, height: 34).background(.tint.opacity(0.10), in: .rect(cornerRadius: 9))
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.name).font(.headline)
                                            Text((item.path as NSString).abbreviatingWithTildeInPath)
                                                .font(.callout).foregroundStyle(Color.primary.opacity(0.82)).truncationMode(.middle)
                                        }
                                        Spacer(minLength: 0)
                                        if !compact { Text(item.lastOpened, style: .relative).font(.callout).foregroundStyle(Color.primary.opacity(0.82)) }
                                    }.lineLimit(1).padding(.vertical, 4).contentShape(.rect)
                                }.buttonStyle(.plain).help("打开 \(item.path)")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: 980, minHeight: max(0, proxy.size.height - 64), alignment: .center)
                .padding(.horizontal, compact ? 16 : 48).padding(.vertical, 32).frame(maxWidth: .infinity)
            }
        }
        .background(LinearGradient(colors: [.accentColor.opacity(0.07), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .topTrailing) {
            Button("收起启动页", systemImage: "chevron.up") { launcher.workbench().hideStart() }
                .labelStyle(.iconOnly).buttonStyle(.borderless).padding(12).help("收起启动页，下次启动时也隐藏")
        }
        .overlay(alignment: .bottom) { Divider() }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL else { return false }
            return model.open(url.path)
        }
    }
}
