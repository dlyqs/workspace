#!/bin/bash
# 生成只用于本机构建 Workspace 的签名证书，只需运行一次。
# 系统按签名识别应用。临时签名每次构建都不同，钥匙串授权会失效；用同一证书签名后，授权在重新构建后仍有效。
# 证书与私钥放在独立的钥匙串文件中，不加入系统信任，也不改动登录钥匙串。删除该目录即可撤销。
set -euo pipefail
dir="${WORKSPACE_SIGNING_DIR:-$HOME/Library/Application Support/Workspace Signing}"
keychain="$dir/signing.keychain-db"
# identity 最后写入，存在即说明上次已完整生成。
[ -f "$dir/identity" ] && { echo "已有签名证书：$dir"; exit 0; }
[ -f "$keychain" ] && security delete-keychain "$keychain"
mkdir -p "$dir"; chmod 700 "$dir"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
umask 077
cat > "$work/config" <<'C'
[req]
distinguished_name = name
x509_extensions = usage
prompt = no
[name]
CN = Workspace Local Signing
[usage]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
C
password=$(/usr/bin/openssl rand -hex 24)
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/config" -keyout "$work/key" -out "$work/certificate" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$work/key" -in "$work/certificate" -out "$work/identity" -passout "pass:$password"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings "$keychain"
security import "$work/identity" -f pkcs12 -k "$keychain" -P "$password" -T /usr/bin/codesign >/dev/null
# 允许 codesign 使用私钥而不弹窗。
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null
printf '%s' "$password" > "$dir/password"
/usr/bin/openssl x509 -in "$work/certificate" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d : > "$dir/identity"
security lock-keychain "$keychain"
echo "已生成签名证书：$dir"
