import ProjectKit
import SwiftUI

struct TextResults: View {
    @Bindable var model: TextSearch
    let feedback: FileFeedback

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            VStack(spacing: 8) {
                if feedback.filters { filters }
                HStack {
                    Text(model.status).foregroundStyle(.secondary).lineLimit(2).help(model.status)
                    Spacer(minLength: 4)
                    if model.pageNumber > 1 || model.hasMore {
                        Button("上一页") { model.changePage(-1) }.disabled(model.pageNumber == 1 || model.searching)
                        Text("第 \(model.pageNumber) 页")
                        Button("下一页") { model.changePage(1) }.disabled(!model.hasMore || model.searching)
                    }
                    Button("刷新", systemImage: "arrow.clockwise") { model.refresh() }.disabled(model.query.term.isEmpty)
                    FilterButton(feedback: feedback, active: hasFilters)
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
                SearchContext(path: hit.path, line: hit.line, previous: hit.previous, current: snippet(hit), next: hit.next)
            }
            Divider()
            SearchFooter(feedback: feedback, keepsResults: true, canOpen: model.selected != nil) { model.openSelected?() }
        }
    }

    private var hasFilters: Bool {
        let query = model.query
        return query.caseSensitive || query.wholeWord || query.includeIgnored || !query.directory.isEmpty || !query.extensions.isEmpty
    }

    @ViewBuilder private var filters: some View {
        HStack(spacing: 16) {
            Toggle("区分大小写", isOn: $model.query.caseSensitive)
            Toggle("整词", isOn: $model.query.wholeWord).help("左右不与文字、数字或下划线相邻")
            IgnoredFilter(included: $model.query.includeIgnored)
            Spacer()
            Button("重置筛选") {
                var query = TextQuery()
                query.term = model.query.term
                model.query = query
            }.disabled(!hasFilters)
        }
        HStack {
            Text("目录")
            TextField("整个项目", text: $model.query.directory).accessibilityLabel("相对目录")
            Text("扩展名")
            TextField("全部，例如 swift, md", text: $model.query.extensions).accessibilityLabel("扩展名")
        }.textFieldStyle(.roundedBorder)
    }

    private func snippet(_ hit: TextHit, compact: Bool = false) -> Text {
        var mark = AttributedString(hit.match)
        mark.backgroundColor = Color.yellow.opacity(0.48)
        mark.font = .system(.callout, design: .monospaced).bold()
        // 先保留命中和它前面的少量文字，避免长行从中间截掉命中本身。
        let limit = compact ? 16 : 30
        let before = hit.before.count > limit ? "…" + String(hit.before.suffix(limit)) : hit.before
        return Text(AttributedString(before) + mark + AttributedString(hit.after))
    }

    private func row(_ hit: TextHit) -> some View {
        let selected = hit.id == model.selected?.id
        return Button {
            model.select(hit)
        } label: {
            HStack(spacing: 10) {
                Text(String(hit.line)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 42, alignment: .trailing)
                snippet(hit, compact: true).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .font(.system(.callout, design: .monospaced)).padding(.horizontal, 8).frame(height: 28)
            .modifier(SearchSelection(selected: selected))
            .contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(hit.label).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct IgnoredFilter: View {
    @Binding var included: Bool

    var body: some View {
        Toggle("包含已忽略", isOn: $included)
            .help("默认跳过依赖、构建目录和可信 Git 项目的忽略项。始终排除 .git、链接和非普通文件。")
    }
}

struct FilterButton: View {
    let feedback: FileFeedback
    let active: Bool

    var body: some View {
        Button(active ? "已筛选" : "筛选", systemImage: feedback.filters ? "chevron.up" : "line.3.horizontal.decrease") {
            feedback.filters.toggle()
        }
        .help(feedback.filters ? "收起筛选" : "展开筛选")
        .accessibilityValue(feedback.filters ? "已展开" : "已收起")
    }
}
