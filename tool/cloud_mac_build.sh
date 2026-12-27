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
  echo "error: 尚未安装 Flutter ${FLUTTER_VERSION}，请先运行 bash tool/cloud_mac_setup.sh。" >&2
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
flutter pub get --enforce-lockfile

if [ "$target" != macos ]; then
  # iOS 版暂时不用 iOS 27 SDK 构建：在 iOS 27 实机上确认正常的版本都是用更早的 SDK 链接的。
  ios_developer_dir="${IOS_DEVELOPER_DIR:-/Applications/Xcode-26.6.app/Contents/Developer}"
  if ! ios_sdk="$(DEVELOPER_DIR="$ios_developer_dir" xcrun --sdk iphoneos --show-sdk-version)"; then
    echo "error: 找不到 Xcode：${ios_developer_dir}。已安装的版本：" >&2
    ls -d /Applications/Xcode*.app >&2
    exit 1
  fi
  if [ "${ios_sdk%%.*}" -ge 27 ]; then
    echo "error: iOS SDK $ios_sdk 太新，请用 Xcode 26 或更早版本（设置 IOS_DEVELOPER_DIR）。" >&2
    exit 1
  fi
  DEVELOPER_DIR="$ios_developer_dir" xcodebuild -version
  # 换过 Xcode 后，旧的中间产物不能沿用。
  rm -rf build/ios
  echo "==> 构建 iOS（iOS SDK ${ios_sdk}）"
  DEVELOPER_DIR="$ios_developer_dir" flutter build ios --release --no-pub --no-codesign
  runner=build/ios/iphoneos/Runner.app/Runner
  built_sdk="$(xcrun vtool -show-build "$runner" | awk '$1 == "sdk" { print $2 }')"
  if [ -z "$built_sdk" ] || [ "${built_sdk%%.*}" -ge 27 ]; then
    echo "error: 构建结果的 SDK 版本是“${built_sdk}”，应低于 27。" >&2
    exit 1
  fi
  if ! otool -L "$runner" | grep '/usr/lib/libsqlite3' >/dev/null; then
    echo "error: 构建结果没有链接系统的 libsqlite3。" >&2
    exit 1
  fi
  echo "==> iOS 检查通过：SDK ${built_sdk}，已链接 libsqlite3"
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
    docker/mcp_tools.py docker/mcp_server.py docker/login_page.py docker/ai-tags.env.example docker/ai-profiles.example.json \
    "$staging/macos/headless/"
  cp doc/headless_doc.md doc/docker_headless.md doc/headless_auth.md doc/headless_ai.md doc/headless_manage.md doc/task_notify.md \
    doc/headless_doc.en.md doc/docker_headless.en.md doc/headless_auth.en.md doc/headless_ai.en.md doc/headless_manage.en.md doc/task_notify.en.md \
    doc/headless_account.md doc/headless_account.en.md doc/headless_settings.md doc/headless_settings.en.md doc/headless_library.md doc/headless_library.en.md \
    "$staging/macos/headless/"
  (cd "$staging/macos" && ditto -c -k --sequesterRsrc . "$out/$base-macos-arm64-unsigned.zip")
fi

(cd "$out" && shasum -a 256 "$base"-* > SHA256SUMS.txt)
echo "==> 完成：$out"
ls -lh "$out"
cat "$out/SHA256SUMS.txt"
