#!/bin/bash
# 分别编译 207b729 与当前工作区的布局、记录读写器。输入输出全在新临时目录。
set -euo pipefail
cd "$(dirname "$0")/.."
base=207b729579efdfaa0735d94a374c22e6d3f2c05f
src=Packages/WorkspaceKit/Sources
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/main.swift" <<'SWIFT'
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let paths = AppPaths(root: root)
let layouts = LayoutStore(paths: paths)
let records = JSONFile<[ProjectRecord]>(url: paths.projectsFile, version: 1)
let sample = ProjectRecord(path: "/Atlas", lastOpened: Date(timeIntervalSince1970: 1720000000), isTrusted: true,
                           expanded: ["Sources"], view: .git, recentFiles: [RecentFile(path: "Sources/Route.swift", line: 23)])
let expected = root.appendingPathComponent("expected.json")
if CommandLine.arguments[2] == "write" {
    var pane = ProjectPane(path: sample.path, view: .git, file: "/Atlas/README.md", directory: "/Atlas/Sources")
    pane.arrangement = .comparisonTerminal
    pane.previousRegion = .terminal
    pane.fileFraction = 0.58
    pane.terminalFraction = 0.31
    let project = PanelDescriptor(kind: .project(pane))
    var layout = WorkspaceLayout()
    let window = layout.openWindow(project)
    layout.insert(PanelDescriptor(kind: .terminal(directory: "/Harbor")), at: .right, of: project.id)
    let other = layout.addTab(PanelDescriptor(kind: .ssh(profileID: UUID())), in: window)!
    layout.renameTab(other, to: "已断开")
    layout.focus(project.id)
    try layouts.save(layout)
    try records.save([sample])
    try JSONEncoder().encode(layout).write(to: expected)
} else {
    let original = try JSONDecoder().decode(WorkspaceLayout.self, from: Data(contentsOf: expected))
    guard let layout = layouts.load(), layout == original,
          case let .loaded(actual) = records.load(), actual == [sample] else { fatalError("互读不一致") }
    try layouts.save(layout)
    try records.save(actual)
    print("OK", CommandLine.arguments[2], "windows", layout.windows.count, "panels", layout.panels.count)
}
SWIFT
for version in old current; do
    mkdir "$tmp/$version"
    for path in WorkspaceCore/{AppPaths,Layout,LayoutStore,WorkspaceLayout}.swift ProjectKit/{ProjectLibrary,FileSearch}.swift; do
        if [ "$version" = old ]; then
            git show "$base:$src/$path" > "$tmp/$version/$(basename "$path")"
        else
            cp "$src/$path" "$tmp/$version/"
        fi
    done
    {
        echo 'import Foundation'
        sed -n '/^public struct ProjectRecord:/,/^}/p' "$tmp/$version/ProjectLibrary.swift"
        sed -n '/^public struct RecentFile:/,/^}/p' "$tmp/$version/FileSearch.swift"
    } > "$tmp/$version/Records.swift"
    swiftc "$tmp/$version"/{AppPaths,Layout,LayoutStore,WorkspaceLayout,Records}.swift "$tmp/main.swift" -o "$tmp/$version/check"
done
"$tmp/old/check" "$tmp/sample" write
"$tmp/current/check" "$tmp/sample" old-to-new
"$tmp/old/check" "$tmp/sample" old-roundtrip
"$tmp/current/check" "$tmp/sample" write
"$tmp/old/check" "$tmp/sample" new-to-old
"$tmp/current/check" "$tmp/sample" new-roundtrip
