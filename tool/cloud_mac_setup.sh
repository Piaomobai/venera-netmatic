#!/bin/bash
# 在云端 Mac 上准备 Flutter、Rust 和 Dart 依赖。可以重复运行，已安装的部分会跳过。
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/tool/cloud_mac_env.sh"
cd "$root"

if [ "$(uname -m)" != arm64 ]; then
  echo "error: 此脚本只支持 Apple 芯片的 Mac。" >&2
  exit 1
fi

echo "==> Xcode"
xcodebuild -version

if [ ! -x "$FLUTTER_HOME/bin/flutter" ]; then
  echo "==> 安装 Flutter $FLUTTER_VERSION"
  # 先解压到临时目录再改名，中断后重新运行不会留下残缺的 SDK。
  work="$(mktemp -d "$HOME/flutter-install.XXXXXX")"
  trap 'rm -rf "$work"' EXIT
  curl --fail --location --retry 3 --silent --show-error \
    --output "$work/flutter.zip" \
    "https://storage.googleapis.com/flutter_infra_release/releases/stable/macos/flutter_macos_arm64_${FLUTTER_VERSION}-stable.zip"
  echo "$FLUTTER_ARM64_SHA256  $work/flutter.zip" | shasum -a 256 -c -
  unzip -q "$work/flutter.zip" -d "$work"
  rm -rf "$FLUTTER_HOME"
  mv "$work/flutter" "$FLUTTER_HOME"
fi

# rhttp 在构建时通过 rustup 安装所需的 Rust 目标；只有 Homebrew 的 rustc 不够。
if ! command -v rustup >/dev/null 2>&1; then
  echo "==> 安装 rustup"
  curl --proto '=https' --tlsv1.2 --fail --silent --show-error https://sh.rustup.rs |
    sh -s -- -y --profile minimal --no-modify-path
fi
rust_version="$(sed -n 's/^channel *= *"\(.*\)"/\1/p' rust-toolchain.toml)"
echo "==> 准备 Rust $rust_version"
rustup toolchain install "$rust_version" --profile minimal --no-self-update
rustup target add --toolchain "$rust_version" \
  aarch64-apple-ios aarch64-apple-darwin x86_64-apple-darwin

if ! command -v pod >/dev/null 2>&1; then
  echo "==> 安装 CocoaPods"
  brew install cocoapods
fi

echo "==> 获取依赖"
flutter config --no-analytics >/dev/null
flutter precache --ios --macos
flutter pub get --enforce-lockfile

echo "==> 完成。运行 bash tool/cloud_mac_build.sh 开始构建。"
