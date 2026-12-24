#!/bin/bash
# 在 Ubuntu 24.04 x86_64 上安装依赖并打包 Linux x64 版，内容与发布工作流一致。
# 用法：bash tool/cloud_linux_build.sh。可以重复运行。
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
. tool/cloud_linux_env.sh

install_apt clang cmake ninja-build pkg-config curl git unzip xz-utils \
  libgtk-3-dev libwebkit2gtk-4.1-dev
install_flutter
install_rust

flutter pub get --enforce-lockfile
flutter build linux --release --no-pub

version="$(app_version)"
name="venera-netmatic-v$version-linux-x64.tar.gz"
bundle=build/linux/x64/release/bundle
copy_headless "$bundle/headless"
mkdir -p cloud-dist
rm -f cloud-dist/*-linux-x64.tar.gz
tar -C build/linux/x64/release -czf "cloud-dist/$name" bundle
write_checksums "$name" SHA256SUMS-linux.txt
