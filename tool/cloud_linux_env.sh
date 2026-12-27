# Linux 与 Android 构建脚本共用的版本和函数。由 cloud_linux_build.sh、cloud_android_build.sh 引入。

# 与 .github/workflows/test-release.yml 的 FLUTTER_VERSION 保持一致；升级时同时更新校验值：
# https://storage.googleapis.com/flutter_infra_release/releases/releases_linux.json
FLUTTER_VERSION=3.47.3
FLUTTER_LINUX_SHA256=988665565cad9091db1baa54bf6d3868bb40e29719592f3c3a164deefd4208e1

FLUTTER_HOME="${FLUTTER_HOME:-$HOME/flutter-$FLUTTER_VERSION}"
export PATH="$FLUTTER_HOME/bin:$HOME/.cargo/bin:$PATH"

if [ "$(uname -s)" != Linux ] || [ "$(uname -m)" != x86_64 ]; then
  echo "error: 只能在 x86_64 Linux 上运行。" >&2
  exit 1
fi

as_root() {
  if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi
}

install_apt() {
  if dpkg -s "$@" >/dev/null 2>&1; then return; fi
  as_root apt-get update
  as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
}

install_flutter() {
  if [ -x "$FLUTTER_HOME/bin/flutter" ]; then return; fi
  echo "==> 安装 Flutter $FLUTTER_VERSION"
  local work
  work="$(mktemp -d "$HOME/flutter-install.XXXXXX")"
  curl --fail --location --retry 3 --silent --show-error --output "$work/flutter.tar.xz" \
    "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz"
  echo "$FLUTTER_LINUX_SHA256  $work/flutter.tar.xz" | sha256sum -c -
  tar -C "$work" -xJf "$work/flutter.tar.xz"
  rm -rf "$FLUTTER_HOME"
  mv "$work/flutter" "$FLUTTER_HOME"
  rm -rf "$work"
  git config --global --add safe.directory "$FLUTTER_HOME"
}

install_rust() {
  if ! command -v rustup >/dev/null 2>&1; then
    echo "==> 安装 rustup"
    curl --proto '=https' --tlsv1.2 --fail --silent --show-error https://sh.rustup.rs |
      sh -s -- -y --profile minimal --no-modify-path
  fi
  local channel
  channel="$(sed -n 's/^channel *= *"\(.*\)"/\1/p' rust-toolchain.toml)"
  rustup toolchain install "$channel" --profile minimal --no-self-update
}

app_version() {
  sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml
}

# 与 .github/workflows/test-release.yml 的 headless 打包清单保持一致。
copy_headless() {
  mkdir -p "$1"
  cp docker/api_server.py docker/ipc_client.py docker/headless_client.py docker/ai_filter.py \
    docker/mcp_tools.py docker/mcp_server.py docker/login_page.py docker/ai-tags.env.example docker/ai-profiles.example.json \
    doc/headless_doc.md doc/docker_headless.md doc/headless_auth.md doc/headless_ai.md doc/headless_manage.md doc/task_notify.md \
    doc/headless_doc.en.md doc/docker_headless.en.md doc/headless_auth.en.md doc/headless_ai.en.md doc/headless_manage.en.md doc/task_notify.en.md \
    doc/headless_settings.md doc/headless_settings.en.md doc/headless_account.md doc/headless_account.en.md doc/headless_library.md doc/headless_library.en.md \
    "$1/"
}

write_checksums() {
  (cd cloud-dist && sha256sum $1 > "$2" && cat "$2" && ls -lh)
}
