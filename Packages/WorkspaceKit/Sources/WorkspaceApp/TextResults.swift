import ProjectKit
import SwiftUI

struct TextResults: View {
    @Bindable var model: TextSearch
    let feedback: FileFeedback

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            VStack(spacing: 8) {
                HStack(spacing: 16) {
                    Toggle("区分大小写", isOn: $model.query.caseSensitive)
                    Toggle("整词", isOn: $model.query.wholeWord).help("左右不与文字、数字或下划线相邻")
                    Toggle("包含已忽略", isOn: $model.query.includeIgnored)
                        .help("默认跳过依赖、构建目录和可信 Git 项目的忽略项。始终排除 .git、链接和非普通文件。")
                    Spacer()
                    Button("刷新", systemImage: "arrow.clockwise") { model.refresh() }.disabled(model.query.term.isEmpty)
                }
                HStack {
                    Text("目录")
                    TextField("整个项目", text: $model.query.directory).accessibilityLabel("相对目录")
                    Text("扩展名")
                    TextField("全部，例如 swift, md", text: $model.query.extensions).accessibilityLabel("扩展名")
                }.textFieldStyle(.roundedBorder)
                HStack {
                    if model.searching { ProgressView("正在查找正文").labelsHidden().controlSize(.mini) }
                    Text(model.status).foregroundStyle(.secondary).lineLimit(2).help(model.status)
                    Spacer(minLength: 4)
                    if model.pageNumber > 1 || model.hasMore {
                        Button("上一页") { model.changePage(-1) }.disabled(model.pageNumber == 1 || model.searching)
                        Text("第 \(model.pageNumber) 页")
                        Button("下一页") { model.changePage(1) }.disabled(!model.hasMore || model.searching)
                    }
                }.frame(minHeight: 20)
            }.font(.callout).controlSize(.small).padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            ScrollViewReader { proxy in
                let hits = model.results
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(hits.enumerated()), id: \.element.id) { index, hit in
                            if index == 0 || hits[index - 1].path != hit.path {
                                Label(hit.path, systemImage: "doc.text")
                                    .font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                                    .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 3).help(hit.path)
                            }
                            row(hit).id(hit.id)
                        }
                    }.padding(.horizontal, 8).padding(.bottom, 6)
                }
                .onChange(of: model.selected?.id, initial: true) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
                .overlay {
                    if model.results.isEmpty && !model.searching {
                        ContentUnavailableView {
                            Label(model.query.term.isEmpty ? "在项目文件中查找文字" : "没有可显示的结果", systemImage: "text.magnifyingglass")
                        } description: {
                            Text(model.query.term.isEmpty ? "按原文匹配。每个文件查找前 10 MiB 内的完整行，跳过二进制文件。"
                                 : "请检查目录、扩展名和匹配选项，文件变更后可刷新。")
                        }
                    }
                }
            }
            if let hit = model.selected {
                Divider()
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(hit.path) · 第 \(hit.line) 行").lineLimit(1).truncationMode(.middle).font(.callout.weight(.medium))
                    Group {
                        Text(verbatim: hit.previous).foregroundStyle(.secondary).lineLimit(1)
                        snippet(hit).lineLimit(2)
                        Text(verbatim: hit.next).foregroundStyle(.secondary).lineLimit(1)
                    }.font(.system(.callout, design: .monospaced))
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 9)
                .background(.quaternary.opacity(0.4))
            }
            Divider()
            HStack {
                Text(feedback.message ?? "↑↓ 预览　↩ " + feedback.destination + "并保留结果　Esc 关闭")
                    .font(.callout).lineLimit(2)
                Spacer()
                Button("打开") { model.openSelected?() }.disabled(model.selected == nil)
            }.padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    private func snippet(_ hit: TextHit) -> Text {
        var mark = AttributedString(hit.match)
        mark.backgroundColor = Color.yellow.opacity(0.48)
        mark.font = .system(.callout, design: .monospaced).bold()
        return Text(AttributedString(hit.before) + mark + AttributedString(hit.after))
    }

    private func row(_ hit: TextHit) -> some View {
        let selected = hit.id == model.selected?.id
        return Button {
            model.select(hit)
        } label: {
            HStack(spacing: 10) {
                Text(String(hit.line)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 42, alignment: .trailing)
                snippet(hit).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .font(.system(.callout, design: .monospaced)).padding(.horizontal, 8).frame(height: 28)
            .modifier(SearchSelection(selected: selected))
            .contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(hit.label).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
