#!/bin/bash
# 用某个旧版本（Git 标签）自己的代码产生一份旧数据，存成升级测试的输入。
# 用法：bash tool/make_upgrade_profile.sh v2.7.1
# 发布新版后运行一次，把产物 test/fixtures/profiles/<标签>.tar.gz 提交。
set -euo pipefail

tag="${1:?用法：make_upgrade_profile.sh <标签>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
cleanup() {
  git -C "$root" worktree remove --force "$work/src" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

git -C "$root" worktree add --quiet --detach "$work/src" "$tag"
cp "$root/tool/make_upgrade_profile_test.dart" "$work/src/test/zz_make_profile_test.dart"
(
  cd "$work/src"
  flutter pub get --enforce-lockfile >/dev/null
  VENERA_PROFILE_OUT="$work/profile" flutter test --no-pub test/zz_make_profile_test.dart
)
mkdir -p "$root/test/fixtures/profiles"
tar -C "$work/profile" --sort=name --owner=0 --group=0 --numeric-owner \
  -czf "$root/test/fixtures/profiles/$tag.tar.gz" .
tar -tzf "$root/test/fixtures/profiles/$tag.tar.gz"
