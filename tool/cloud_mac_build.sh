#!/bin/bash
# 构建未签名的 iOS IPA 和 macOS ZIP，文件名和内容与发布工作流一致。
# 用法：bash tool/cloud_mac_build.sh [ios|macos|all]，默认 all。
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/tool/cloud_mac_env.sh"
cd "$root"

target="${1:-all}"
case "$target" in
  ios|macos|all) ;;
  *)
    echo "用法：$0 [ios|macos|all]" >&2
    exit 2
    ;;
esac

if [ ! -x "$FLUTTER_HOME/bin/flutter" ]; then
  echo "error: 尚未安装 Flutter $FLUTTER_VERSION，请先运行 bash tool/cloud_mac_setup.sh。" >&2
  exit 1
fi

version="$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml)"
base="venera-netmatic-v$version"
out="$root/cloud-dist"
staging="$(mktemp -d "${TMPDIR:-/tmp}/venera-package.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

# 清掉上次的安装包，避免把旧版本当作这次的结果下载。
rm -rf "$out"
mkdir -p "$out"

xcodebuild -version
# 云端 Mac 的钥匙串里存有 github.com 凭据，xcodebuild 下载 Swift 依赖时会弹窗等待，日志里看不到。
echo "提示：如果弹出 xcodebuild 要使用钥匙串中 github.com 信息的窗口，点 Deny；依赖都是公开的，不需要密码。"
flutter pub get --enforce-lockfile

if [ "$target" != macos ]; then
  echo "==> 构建 iOS"
  flutter build ios --release --no-pub --no-codesign
  mkdir -p "$staging/Payload"
  cp -R build/ios/iphoneos/Runner.app "$staging/Payload/"
  ditto -c -k --sequesterRsrc --keepParent "$staging/Payload" "$out/$base-ios-unsigned.ipa"
fi

if [ "$target" != ios ]; then
  echo "==> 构建 macOS"
  flutter build macos --release --no-pub
  mkdir -p "$staging/macos/headless"
  ditto "build/macos/Build/Products/Release/Venera Netmatic.app" "$staging/macos/Venera Netmatic.app"
  # 与 .github/workflows/test-release.yml 的 macOS 打包清单保持一致。
  cp docker/api_server.py docker/ipc_client.py docker/headless_client.py docker/ai_filter.py \
    docker/mcp_tools.py docker/mcp_server.py docker/ai-tags.env.example docker/ai-profiles.example.json \
    "$staging/macos/headless/"
  cp doc/headless_doc.md doc/docker_headless.md doc/headless_auth.md doc/headless_ai.md \
    "$staging/macos/headless/"
  (cd "$staging/macos" && ditto -c -k --sequesterRsrc . "$out/$base-macos-arm64-unsigned.zip")
fi

(cd "$out" && shasum -a 256 "$base"-* > SHA256SUMS.txt)
echo "==> 完成：$out"
ls -lh "$out"
cat "$out/SHA256SUMS.txt"
