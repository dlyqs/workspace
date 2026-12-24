#!/bin/bash
# 生成可本地运行的 Workspace.app。只需命令行工具，不依赖 Xcode。
# 用法：Scripts/build-app.sh [输出目录，默认 dist]。试用版放在 dist/preview，不影响正在运行的 dist/Workspace.app。
# 先运行一次 Scripts/setup-signing.sh，可避免每次重新构建后钥匙串重新询问。也可用 WORKSPACE_SIGN_IDENTITY 指定已有的证书。
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/swiftpm-env.sh
package=Packages/WorkspaceKit
# 一次构建全部产物，分别构建会重复规划和编译。
swift build -c release --package-path "$package"
bin=$(swift build -c release --package-path "$package" --show-bin-path)

app="${1:-dist}/Workspace.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp "$bin/Workspace" "$app/Contents/MacOS/Workspace"
cp "$bin/SSHAskPass" "$app/Contents/Helpers/SSHAskPass"
# 由 Scripts/make-icon.swift 生成。
cp Assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
# 随应用分发的第三方代码必须附带许可证。新增依赖时在此登记。
checkouts="$package/.build/checkouts"
{
  for entry in SwiftTerm/LICENSE swift-cmark/COPYING; do
    printf '==== %s ====\n\n' "${entry%%/*}"; cat "$checkouts/$entry"; printf '\n\n'
  done
} > "$app/Contents/Resources/ThirdPartyLicenses.txt"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.workspace.Workspace</string>
<key>CFBundleName</key><string>Workspace</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleExecutable</key><string>Workspace</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleDocumentTypes</key><array><dict>
  <key>CFBundleTypeName</key><string>Markdown 文档</string>
  <key>CFBundleTypeRole</key><string>Viewer</string>
  <key>LSHandlerRank</key><string>Alternate</string>
  <key>LSItemContentTypes</key><array><string>net.daringfireball.markdown</string></array>
</dict></array>
<key>UTImportedTypeDeclarations</key><array><dict>
  <key>UTTypeIdentifier</key><string>net.daringfireball.markdown</string>
  <key>UTTypeDescription</key><string>Markdown 文档</string>
  <key>UTTypeConformsTo</key><array><string>public.plain-text</string></array>
  <key>UTTypeTagSpecification</key><dict>
    <key>public.filename-extension</key><array><string>md</string><string>markdown</string></array>
  </dict>
</dict></array>
</dict></plist>
P
identity="${WORKSPACE_SIGN_IDENTITY:--}"
signing="${WORKSPACE_SIGNING_DIR:-$HOME/Library/Application Support/Workspace Signing}"
sign=(codesign --force --options runtime)
if [ "$identity" = - ] && [ -f "$signing/identity" ]; then
  identity=$(cat "$signing/identity")
  security unlock-keychain -p "$(cat "$signing/password")" "$signing/signing.keychain-db"
  trap 'security lock-keychain "$signing/signing.keychain-db"' EXIT
  sign+=(--keychain "$signing/signing.keychain-db")
fi
[ "$identity" = - ] && echo "使用临时签名，下次构建后需重新授权。运行 Scripts/setup-signing.sh 可避免。"
"${sign[@]}" --sign "$identity" --identifier app.workspace.SSHAskPass "$app/Contents/Helpers/SSHAskPass"
"${sign[@]}" --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
plutil -lint -s "$app/Contents/Info.plist"
echo "$app"
