# 云端 Mac 安装与构建脚本共用的版本和路径。由 cloud_mac_setup.sh 和 cloud_mac_build.sh 引入。
# macOS 自带 bash 3.2，这里不能使用 mapfile、关联数组等新语法。

# 与 .github/workflows/test-release.yml 的 FLUTTER_VERSION 保持一致；升级时同时更新校验值：
# https://storage.googleapis.com/flutter_infra_release/releases/releases_macos.json
FLUTTER_VERSION=3.47.3
FLUTTER_ARM64_SHA256=66144a7cd691059c8c73bfce24178fb9ea2c95d798db8d56d1e2411e760f6583

FLUTTER_HOME="$HOME/flutter-$FLUTTER_VERSION"
# 云端环境不读取 zsh 配置文件，每个脚本都要自己设置 PATH。
export PATH="$FLUTTER_HOME/bin:$HOME/.cargo/bin:$PATH"
export LANG=en_US.UTF-8

if [ "$(uname -s)" != Darwin ]; then
  echo "error: 只能在 macOS 上运行；Android、Windows 和 Linux 请使用各自的构建环境。" >&2
  exit 1
fi
