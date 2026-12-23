# 用法：source Scripts/swiftpm-env.sh
# 部分机器的命令行工具残留旧版 *.private.swiftinterface，会遮蔽新版 PackageDescription，
# 使所有 Package.swift 编译失败。检测到时复制一份干净的清单库到 .build，不改系统目录。
_ws_root="${WORKSPACE_ROOT:-$(git rev-parse --show-toplevel)}"
_ws_pm="$(dirname "$(dirname "$(xcrun --find swiftc)")")/lib/swift/pm"
if find "$_ws_pm" -name '*.private.swiftinterface' 2>/dev/null | grep -q .; then
  _ws_shim="$_ws_root/.build/swiftpm-libs"
  if [ ! -d "$_ws_shim/ManifestAPI" ] || [ "$_ws_pm/ManifestAPI/libPackageDescription.dylib" -nt "$_ws_shim/.stamp" ]; then
    mkdir -p "$_ws_shim"
    cp -R "$_ws_pm/." "$_ws_shim/"
    find "$_ws_shim" -name '*.private.swiftinterface' -delete
    touch "$_ws_shim/.stamp"
  fi
  export SWIFTPM_CUSTOM_LIBS_DIR="$_ws_shim"
fi
unset _ws_root _ws_pm _ws_shim
