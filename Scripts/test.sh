#!/bin/bash
# 构建一次，再并行运行互不依赖的测试组。用法：Scripts/test.sh [组名...]
# 真实 CLI 与钥匙串测试：WORKSPACE_TEST_KEYCHAIN=1 Scripts/test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
source Scripts/swiftpm-env.sh
package=Packages/WorkspaceKit
groups=("$@"); [ $# -eq 0 ] && groups=(CoreTests AccountsTests OpenAITests ClaudeTests CursorTests AntigravityTests GitTests ReaderTests ProjectTests TerminalTests SSHTests)

# 只有命令行工具时，SwiftPM 偶尔漏传 Swift Testing 的宏插件目录。
flags=()
plugins="$(dirname "$(dirname "$(xcrun --find swiftc)")")/lib/swift/host/plugins/testing"
[ -d "$plugins" ] && flags=(-Xswiftc -plugin-path -Xswiftc "$plugins")

logs=$(mktemp -d)
trap 'rm -rf "$logs"' EXIT
if ! swift build --build-tests --package-path "$package" "${flags[@]}" >"$logs/build" 2>&1; then
  grep -E 'error:|note:' "$logs/build" | grep -E '^/|macro expansion' | sort -u; exit 1
fi
grep -E '/(Sources|Tests)/.*warning:' "$logs/build" | sort -u

pids=()
for group in "${groups[@]}"; do
  swift test --skip-build --package-path "$package" "${flags[@]}" --filter "^$group\." >"$logs/$group" 2>&1 &
  pids+=($!)
done
failed=0
for index in "${!groups[@]}"; do
  wait "${pids[$index]}" || failed=1
  echo "== ${groups[$index]}"
  grep -E '✘|↳ [^TP]|skipped|Test run with [1-9]|error:|crash|signal' "$logs/${groups[$index]}"
done
exit $failed
