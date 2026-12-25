#!/bin/bash
# 在保管签名密钥的电脑上签名 cloud_android_build.sh 产出的 APK，并核对证书与历史版本一致。
# 用法：bash tool/sign_android_apks.sh <密钥库文件> <未签名 APK 所在目录>
# 密码从密钥库同目录的 key.properties 读取；没有该文件时会提示输入，不回显。
# 需要 Java 和 Android SDK build-tools；可用环境变量 APKSIGNER 指定 apksigner。
set -euo pipefail

# 2.7.1 及更早正式版的签名证书，与发布工作流一致。证书不同的 APK 无法覆盖安装。
expected=499547cac60f6776668967405aed1a5136f2d5f7089fa3e6cac5fb18ce7308cb

if [ $# -ne 2 ] || [ ! -f "$1" ] || [ ! -d "$2" ]; then
  echo "用法：$0 <密钥库文件> <未签名 APK 所在目录>" >&2
  exit 2
fi
keystore="$1"
apks="$2"

apksigner="${APKSIGNER:-}"
if [ -z "$apksigner" ]; then
  for sdk in "${ANDROID_HOME:-}" "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
    [ -n "$sdk" ] && [ -d "$sdk/build-tools" ] || continue
    apksigner="$(find "$sdk/build-tools" -type f -name apksigner | sort | tail -n 1)"
    [ -n "$apksigner" ] && break
  done
fi
if [ -z "$apksigner" ]; then
  echo "error: 找不到 apksigner，请安装 Android SDK build-tools 或设置 APKSIGNER。" >&2
  exit 1
fi

property() {
  sed -n "s/^$1=//p" "$(dirname "$keystore")/key.properties" 2>/dev/null | tr -d '\r' | head -n 1 || true
}
STORE_PASS="$(property storePassword)"
KEY_PASS="$(property keyPassword)"
alias="$(property keyAlias)"
if [ -z "$STORE_PASS" ]; then
  read -rs -p "密钥库密码：" STORE_PASS
  echo
fi
if [ -z "$KEY_PASS" ]; then
  read -rs -p "密钥密码（与密钥库相同则直接回车）：" KEY_PASS
  echo
  KEY_PASS="${KEY_PASS:-$STORE_PASS}"
fi
export STORE_PASS KEY_PASS

count=0
for apk in "$apks"/*-unsigned.apk; do
  [ -f "$apk" ] || break
  out="${apk%-unsigned.apk}.apk"
  "$apksigner" sign --ks "$keystore" ${alias:+--ks-key-alias "$alias"} \
    --ks-pass env:STORE_PASS --key-pass env:KEY_PASS --out "$out" "$apk"
  # apksigner 37 改了签名者标签，直接对证书内容取哈希。
  digest="$("$apksigner" verify --print-certs-pem "$out" |
    sed -n '/BEGIN CERTIFICATE/,/END CERTIFICATE/p' |
    openssl x509 -outform DER | shasum -a 256 | cut -d ' ' -f 1)"
  if [ "$digest" != "$expected" ]; then
    rm -f "$out" "$out.idsig"
    echo "error: 这不是历史版本使用的签名密钥（证书 SHA-256 ${digest}）。" >&2
    exit 1
  fi
  rm -f "$out.idsig"
  echo "已签名并通过证书核对：$out"
  count=$((count + 1))
done
if [ "$count" -eq 0 ]; then
  echo "error: $apks 中没有 *-unsigned.apk。" >&2
  exit 1
fi
