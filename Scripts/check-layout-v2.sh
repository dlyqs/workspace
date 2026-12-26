#!/bin/bash
# 只在临时目录内互读。直接编译旧版的 LayoutStore，以覆盖版本封装、校验和隔离路径。
set -euo pipefail
cd "$(dirname "$0")/.."
baseline=ab93c6c3b9605adc34eacf21b581b9468d4ed14e
sourceDir=Packages/WorkspaceKit/Sources/WorkspaceCore
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/old"
for name in AppPaths Layout LayoutStore WorkspaceLayout; do
    git show "$baseline:$sourceDir/$name.swift" > "$scratch/old/$name.swift"
done
cat > "$scratch/main.swift" <<'SWIFT'
import Foundation

let url = URL(fileURLWithPath: CommandLine.arguments[2])
let store = LayoutStore(url: url)
if CommandLine.arguments[1] == "write" {
    var layout = WorkspaceLayout()
    var pane = ProjectPane(path: "/sample", view: .git, section: .log, file: "/sample/a", directory: "/sample/sub")
    #if CANDIDATE
    for mode in ProjectArrangement.allCases {
        pane.arrangement = mode
        pane.previousRegion = .terminal
        pane.lastContent = .git
        pane.terminalFraction = 0.4
        layout.openWindow(PanelDescriptor(kind: .project(pane)))
    }
    #else
    layout.openWindow(PanelDescriptor(kind: .project(pane)))
    #endif
    try store.save(layout)
    print(layout.panels.count)
} else {
    guard let layout = store.load(), layout.panels.count == Int(CommandLine.arguments[3]) else { fatalError("布局回读失败") }
    for item in layout.panels {
        guard case let .project(pane) = item.kind else { fatalError("面板丢失") }
        precondition(pane.path == "/sample" && pane.view == .git && pane.section == .log)
        precondition(pane.file == "/sample/a" && pane.directory == "/sample/sub" && !pane.isPinned)
        #if CANDIDATE
        precondition(pane.arrangement == .single)
        #endif
    }
    print("v2 OK (\(layout.panels.count))")
}
SWIFT
swiftc "$scratch"/old/*.swift "$scratch/main.swift" -o "$scratch/baseline"
swiftc -D CANDIDATE "$sourceDir"/{AppPaths,Layout,LayoutStore,WorkspaceLayout}.swift "$scratch/main.swift" -o "$scratch/candidate"
layout="$scratch/layout-v2.json"
"$scratch/candidate" read "$layout" "$("$scratch/baseline" write "$layout")"
"$scratch/baseline" read "$layout" "$("$scratch/candidate" write "$layout")"
