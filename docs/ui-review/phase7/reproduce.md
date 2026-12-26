# 在隔离环境复测

从仓库根目录运行。需要已缓存的锁定依赖、Swift 命令行工具和 Node。所有项目、远端、登录记录和终端输入均由测试创建。不要将任何真实登录开关带入测试。测试不运行 Workspace.app。

```bash
set -e
p=Packages/WorkspaceKit
tmp=$(mktemp -d)
mkdir "$tmp/home" "$tmp/sign" "$tmp/base"
printf '%s\n' "PROMPT='› '" "RPROMPT=''" > "$tmp/home/.zshrc"
export HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" ZDOTDIR="$tmp/home"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL=file
export WORKSPACE_SIGNING_DIR="$tmp/sign" WORKSPACE_SIGN_IDENTITY=-
unset WORKSPACE_TEST_KEYCHAIN WORKSPACE_TEST_LOCAL SSH_AUTH_SOCK WORKSPACE_SSH_PYTHON
source Scripts/swiftpm-env.sh
plugins="$(dirname "$(dirname "$(xcrun --find swiftc)")")/lib/swift/host/plugins/testing"
Scripts/test.sh --isolated
node docs/prototypes/window-redesign.test.mjs
Scripts/check-layout-v2.sh
Scripts/check-ui-compatibility.sh
git diff --check HEAD
```

## 同一份样本

用 `207b729` 的原始业务源码，增加记录样本、绘图和计时所需的测试代码。旧版没有本地提交确认页，记录它提交前最后可见的列表，避免导致实际提交。两版均保留各自的窗口与 Git 实现。

```bash
git archive 207b729 Packages/WorkspaceKit | tar -x -C "$tmp/base"
b="$tmp/base/$p"
mkdir "$b/.build"
cp -R "$p/.build/"{checkouts,repositories,workspace-state.json} "$b/.build/"
cp "$p"/Sources/WorkspaceBench/{ReaderBench,GitBench}.swift "$b/Sources/WorkspaceBench/"
cp "$p"/Tests/ProjectTests/{ReviewBenchmark,OpeningBenchmark,SurfaceComparisonTests}.swift "$b/Tests/ProjectTests/"
sed -n '1,/^}$/p' "$p/Tests/ProjectTests/WorkspaceReviewTests.swift" > "$b/Tests/ProjectTests/WorkspaceReviewTests.swift"
sed -i '' 's/^    init() async throws {/    init(projectName: String = "示例项目") async throws {/;s/project = root.appendingPathComponent("示例项目")/project = root.appendingPathComponent(projectName)/' "$b/Tests/ProjectTests/ProjectTests.swift"
swift test --disable-automatic-resolution --package-path "$b" -c release -Xswiftc -plugin-path -Xswiftc "$plugins" -Xswiftc -DUI_REFERENCE --filter 'ProjectTests.OpenList/compareSurfaces'
swift test --disable-automatic-resolution --package-path "$p" -c release -Xswiftc -plugin-path -Xswiftc "$plugins" --filter 'ProjectTests.OpenList/compareSurfaces'
```

## Release 采样

每次单独运行一个专项，避免同进程其他测试改变首次显示条件。按原版、候选、候选、原版顺序交替，记录负载与供电。下列命令使用 SwiftPM 的测试入口。正式计时可在编译完成后用工具链自带的 `swiftpm-testing-helper` 直接执行同一 Release 测试包和过滤条件。空闲用独立进程，每次新建临时主目录。

```bash
export WORKSPACE_PANEL_BENCH=1 WORKSPACE_TEXT_BENCH=1 WORKSPACE_FILE_BENCH=1
export WORKSPACE_OPEN_BENCH=1 WORKSPACE_DIFF_BENCH=1
for label in old1 new1 new2 old2; do
  case "$label" in old*) project=$b ;; new*) project=$p ;; esac
  export WORKSPACE_UI_REVIEW="$tmp/$label" WORKSPACE_COMPARISON_DIR="$tmp/$label"
  mkdir "$tmp/$label"
  for test in OpenList/firstSelection ProjectWindows/projectSwitchBenchmark ReviewBenchmark/firstPaint OpenList/reviewSurfaces OpenList/compareSurfaces ProjectWindows/fileSearchBenchmark ProjectWindows/textSearchBenchmark ProjectWindows/searchLifetimeBenchmark; do
    uptime
    swift test --package-path "$project" --skip-build -c release --filter "ProjectTests.$test"
  done
  for mode in mixed memory tabs startup git reader idle; do
    uptime
    if [ "$mode" = idle ]; then
      mkdir "$tmp/$label/idle"
      HOME="$tmp/$label/idle" CFFIXED_USER_HOME="$tmp/$label/idle" ZDOTDIR="$tmp/$label/idle" "$project/.build/release/WorkspaceBench" idle
    else
      "$project/.build/release/WorkspaceBench" "$mode"
    fi
  done
done
```

## 单独复核极长表格

标准 `reader` 的表格在四组大文档之后，每轮仅有 3 次。为检查个别停顿的影响，从同一夹具抽出表格，每轮另起进程独立测 30 次。采用相同解析、布局、计时和绘图函数。相对于原来的整组测试，这项只改变进程前置负载和样本量。

```bash
{
  sed -e 's/@MainActor var drawsBitmaps = true/let drawsBitmaps = true/' -e '/^    await measure(/ { /一万行表格/!d; s/runs: 3)/runs: 30)/; }' "$p/Sources/WorkspaceBench/ReaderBench.swift"
  sed -n '/^func footprintMiB(/,/^}/p; /^func percentile(/,/^}/p' "$p/Sources/WorkspaceBench/main.swift"
  printf '%s\n' '_ = NSApplication.shared' 'await runReaderBench()'
} > "$tmp/isolated-table.swift"
for k in base candidate; do
  project="$p"
  if [[ "$k" == base ]]; then project="$b"; fi
  rel="$project/.build/release"
  cm="$project/.build/checkouts/swift-cmark"
  swiftc -O -swift-version 6 -target arm64-apple-macosx15.0 -I "$rel" -I "$cm/src/include" -I "$cm/extensions/include" "$rel"/{WorkspaceCore,ProjectKit,GitKit,ReaderKit,cmark-gfm,cmark-gfm-extensions}.o "$tmp/isolated-table.swift" -o "$tmp/table-$k"
done
for k in base candidate candidate base; do "$tmp/table-$k"; done
```

## 关闭文档后的内存

整组 `reader` 包含位图、切换源码、异步释放和系统缓存。另起进程直接打开阅读视图，复用相同的正文生成器，不生成位图。每次重新创建视图。第 20、120 次各静置 5 秒，再连续三次打开 10 MiB 文档，每次都记录关闭时和 5 秒后数据。原版用原有的 `cancel()` 拆除，候选按当前的 `close()` 路径拆除。弱引用只跟踪视图，不能排除底层资源滞留。下面使用本机 SwiftPM 的扁平 Release 目录。

```bash
{
  printf '%s\n' 'import AppKit' 'import ReaderKit' 'import Darwin'
  sed -n '/^func markdownSample(/,/^}/p' "$p/Sources/WorkspaceBench/ReaderBench.swift"
  sed -n '/^func footprintMiB(/,/^}/p' "$p/Sources/WorkspaceBench/main.swift"
  cat docs/ui-review/phase7/residency.swift
} > "$tmp/read-check.swift"
for project in "$b" "$p"; do
  rel="$project/.build/release"
  cm="$project/.build/checkouts/swift-cmark"
  flag=""
  if [ "$project" = "$b" ]; then flag=-DUI_REFERENCE; fi
  swiftc -O $flag -swift-version 6 -target arm64-apple-macosx15.0 -I "$rel" -I "$cm/src/include" -I "$cm/extensions/include" \
    "$rel"/{ReaderKit,cmark-gfm,cmark-gfm-extensions}.o "$tmp/read-check.swift" -o "$tmp/read-check"
  "$tmp/read-check"
done
```

扩展测试只在候选上增加 TextKit 对象的弱引用计数，分别量独立视图和挂到隐藏窗口后再拆除的视图。用 Release 测试构建，分四次在第 20、120、220、320 次关闭后静置 5 秒，观察内存是否持续增长。最后一次另外处理默认运行循环的待办事件，静置时每约 16 ms 处理一次，仍不显示窗口或模拟输入。

```bash
sed -i '' 's/^import ReaderKit$/@testable import ReaderKit/' "$tmp/read-check.swift"
swiftc -O -DEXTENDED -swift-version 6 -target arm64-apple-macosx15.0 -I "$rel" -I "$cm/src/include" -I "$cm/extensions/include" \
  "$rel"/{ReaderKit,cmark-gfm,cmark-gfm-extensions}.o "$tmp/read-check.swift" -o "$tmp/read-extended"
"$tmp/read-extended"
"$tmp/read-extended" attached
"$tmp/read-extended" attached events
```

另测实际的阅读与源码往返。复用 1 MiB 项目预览，每轮在第 20、120、220、320 次往返后静置 5 秒。两轮各启一个独立进程。

```bash
{
  sed -n '1,/^}/p' "$p/Sources/WorkspaceBench/ReaderBench.swift"
  sed -n '/^func footprintMiB(/,/^}/p' "$p/Sources/WorkspaceBench/main.swift"
  cat docs/ui-review/phase7/read-switch.swift
} > "$tmp/roundtrip.swift"
swiftc -O -swift-version 6 -target arm64-apple-macosx15.0 -I "$rel" -I "$cm/src/include" -I "$cm/extensions/include" \
  "$rel"/{WorkspaceCore,ProjectKit,GitKit,ReaderKit,cmark-gfm,cmark-gfm-extensions}.o "$tmp/roundtrip.swift" -o "$tmp/read-switch"
for i in 1 2; do "$tmp/read-switch"; done
```

## 外观和动作

```bash
swift docs/ui-review/phase7/contrast.swift
# 以下是本次 Apple Silicon、Swift 6.4.2 的 Release 目录结构。
for project in "$b" "$p"; do
  rel="$project/.build/release"
  swiftc -swift-version 6 -target arm64-apple-macosx15.0 -I "$rel" \
    "$rel"/{WorkspaceCore,WorkbenchKit,TerminalKit,SSHKit,SwiftTerm}.o \
    docs/ui-review/phase7/compact.swift -o "$tmp/compact"
  if [ "$project" = "$b" ]; then name=before; else name=after; fi
  "$tmp/compact" "$tmp/$name-compact-150.png"
done
swift test --package-path "$p" --skip-build -c release --filter 'ProjectTests.OpenList/sidebarRespectsDisplaySettingsAndRapidChanges'
```

[配色核算](contrast.swift)在四种 AppKit 外观中解析系统色，把选中底色、行底色、字色和焦点色按 sRGB 的覆盖关系合成后计算相对亮度比。辅助色取主标签色 80% 不透明度。图标采样包括标题栏的问题警示、侧栏普通图标和选中图标。仅核对列出的颜色组合，无法替代显示器、实际系统强调色、抗锯齿及窗口层叠检查。

测试使用隐藏窗口的真实第一响应者。首次选中计到 `reveal` 返回，焦点计到布局完成且目标面板已接受输入。终端需看到回显计算结果，文件和差异需要实际文本控件包含对应的第 100 行，再绘制面板。Git 的冷样本从恢复信任的临时仓库开始，包含 Git 探测、状态、首次显示和差异读取。文件在已打开的同一项目中新建独立面板。另有 30 个新建差异容器单独测已有状态时的 200 行变更。

手动使用本地签名构建时，先在新隔离目录下确认没有证书或身份文件，输出必须是空的新路径。不要覆盖原版或任何试用包。

```bash
out=$(mktemp -d dist/ui-p7-retest.XXXXXX)
Scripts/build-app.sh "$out"
codesign --verify --deep --strict --verbose=2 "$out/Workspace.app"
shasum -a 256 "$out/Workspace.app/Contents/MacOS/Workspace"
```
