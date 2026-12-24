#!/bin/bash
# 在 x86_64 Linux 上安装 Android 工具链并构建 4 个未签名 APK。签名用 tool/sign_android_apks.sh，
# 在保管密钥的电脑上进行，密钥不要上传到云主机。
# 用法：ACCEPT_ANDROID_LICENSES=yes bash tool/cloud_android_build.sh
# 设置该变量表示你同意 Android SDK 许可条款：https://developer.android.com/studio/terms
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
. tool/cloud_linux_env.sh

if [ "${ACCEPT_ANDROID_LICENSES:-}" != yes ]; then
  echo "error: 请先阅读并同意 Android SDK 许可条款，再设置 ACCEPT_ANDROID_LICENSES=yes。" >&2
  exit 1
fi
if [ -e android/key.properties ]; then
  echo "error: 云端构建只产出未签名 APK，请不要把 android/key.properties 带进来。" >&2
  exit 1
fi

install_apt curl git unzip xz-utils openjdk-17-jdk-headless
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
install_flutter
install_rust

export ANDROID_HOME="${ANDROID_HOME:-$HOME/android-sdk}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
sdkmanager="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
if [ ! -x "$sdkmanager" ]; then
  echo "==> 安装 Android 命令行工具"
  work="$(mktemp -d)"
  curl --fail --location --retry 3 --silent --show-error --output "$work/tools.zip" \
    "https://dl.google.com/android/repository/commandlinetools-linux-13114758_latest.zip"
  unzip -q "$work/tools.zip" -d "$work"
  mkdir -p "$ANDROID_HOME/cmdline-tools"
  rm -rf "$ANDROID_HOME/cmdline-tools/latest"
  mv "$work/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
  rm -rf "$work"
fi

# sdkmanager 不读取代理环境变量，需要时显式传入。
proxy_args=()
if [ -n "${HTTPS_PROXY:-}" ]; then
  hostport="${HTTPS_PROXY#*://}"
  hostport="${hostport%/}"
  proxy_args=(--proxy=http "--proxy_host=${hostport%:*}" "--proxy_port=${hostport##*:}")
fi
(yes || true) | "$sdkmanager" "${proxy_args[@]}" --licenses >/dev/null
"$sdkmanager" "${proxy_args[@]}" "platform-tools" "ndk;28.2.13676358" >/dev/null

flutter config --no-analytics >/dev/null
flutter pub get --enforce-lockfile
flutter build apk --release --no-pub

version="$(app_version)"
base="venera-netmatic-v$version"
mkdir -p cloud-dist
rm -f cloud-dist/*.apk
for abi in arm64-v8a armeabi-v7a x86_64; do
  cp "build/app/outputs/flutter-apk/app-$abi-release.apk" "cloud-dist/$base-$abi-release-unsigned.apk"
done
cp build/app/outputs/flutter-apk/app-release.apk "cloud-dist/$base-release-unsigned.apk"
write_checksums "$base-*-unsigned.apk" SHA256SUMS-android.txt
