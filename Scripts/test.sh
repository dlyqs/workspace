#!/bin/bash
# 构建一次，再并行运行互不依赖的测试组。用法：Scripts/test.sh [组名...]
# 隔离回归用 Scripts/test.sh --isolated，使用临时主目录并跳过真客户端。
# 真实 CLI 与钥匙串测试：WORKSPACE_TEST_KEYCHAIN=1 Scripts/test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
source Scripts/swiftpm-env.sh
package=Packages/WorkspaceKit
logs=$(mktemp -d) || exit 1
trap 'rm -rf "$logs"' EXIT
skip=()
if [[ ${1:-} == --isolated ]]; then
  shift
  mkdir "$logs/home" || exit 1
  export HOME="$logs/home" CFFIXED_USER_HOME="$logs/home" ZDOTDIR="$logs/home"
  unset WORKSPACE_TEST_KEYCHAIN WORKSPACE_TEST_LOCAL WORKSPACE_SSH_PYTHON SSH_AUTH_SOCK
  export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0 GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
  skip=(--skip 'Real(CodexCLI|ClaudeCode|GrokCLI)')
fi
groups=("$@"); [ $# -eq 0 ] && groups=(CoreTests AccountsTests OpenAITests ClaudeTests CursorTests AntigravityTests GitTests ReaderTests ProjectTests TerminalTests SSHTests)

# 只有命令行工具时，SwiftPM 偶尔漏传 Swift Testing 的宏插件目录。
flags=()
plugins="$(dirname "$(dirname "$(xcrun --find swiftc)")")/lib/swift/host/plugins/testing"
[ -d "$plugins" ] && flags=(-Xswiftc -plugin-path -Xswiftc "$plugins")

if ! swift build --build-tests --package-path "$package" "${flags[@]}" >"$logs/build" 2>&1; then
  grep -E 'error:|note:' "$logs/build" | grep -E '^/|macro expansion' | sort -u; exit 1
fi
grep -E '/(Sources|Tests)/.*warning:' "$logs/build" | sort -u

pids=()
for group in "${groups[@]}"; do
  swift test --skip-build --package-path "$package" "${flags[@]}" --filter "^$group\." ${skip[@]+"${skip[@]}"} >"$logs/$group" 2>&1 &
  pids+=($!)
done
failed=0
for index in "${!groups[@]}"; do
  wait "${pids[$index]}" || failed=1
  echo "== ${groups[$index]}"
  grep -E '✘|↳ [^TP]|skipped|Test run with [1-9]|error:|crash|signal' "$logs/${groups[$index]}"
done
exit $failed
