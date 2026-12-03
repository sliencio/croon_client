#!/bin/bash
set -euo pipefail

fail() {
  printf '错误：%s\n' "$*" >&2
  exit 1
}

require_tools() {
  local tool
  for tool in "$@"; do
    command -v "$tool" >/dev/null || fail "找不到 $tool，请先安装并加入 PATH。"
  done
}

[[ "$(uname -s)" == Darwin ]] || fail "请在 macOS 上运行此脚本。"
project="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
version="$(awk '$1 == "version:" { print $2; exit }' "$project/pubspec.yaml")"
version="${version%%+*}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] ||
  fail "无法从 pubspec.yaml 读取应用版本。"
desktop="$HOME/Desktop"
output="$desktop/croon-client_${version}_macos_arm64.zip"
[[ -d "$desktop" ]] || fail "找不到桌面目录：$desktop"
[[ ! -d "$output" ]] || fail "产物路径是目录：$output"

# Finder 启动的 Terminal 可能没有加载 Flutter 的 PATH。
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/development/flutter/bin:$HOME/flutter/bin"
require_tools git tar shasum flutter xcodebuild ditto unzip codesign lipo
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcodebuild -checkFirstLaunchStatus || fail "请先安装完整的 Xcode 并完成首次配置。"

stage="$(mktemp -d "${TMPDIR:-/tmp}/croon-package.XXXXXXXX")"
pending=
cleanup() {
  if [[ -n "$pending" ]]; then rm -f -- "$pending"; fi
  rm -rf -- "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# 复制当前工作区中的源码，Flutter 生成的文件只会写入临时目录。
copy_sources() (
  local source="$1" destination="$2" entry
  shift 2
  mkdir -p "$destination"
  cd "$source"
  git ls-files -z --cached --others --exclude-standard -- "$@" |
    while IFS= read -r -d '' entry; do
      if [[ -e "$entry" || -L "$entry" ]]; then printf '%s\0' "$entry"; fi
    done |
    COPYFILE_DISABLE=1 tar -cf - --null -T - |
    tar -xf - -C "$destination"
)

publish() {
  local source="$1" destination="$2"
  pending="$(mktemp "$desktop/.croon-package.XXXXXXXX")"
  install -m 644 "$source" "$pending"
  # 新包通过验证并写入完整后，再替换同版本的旧包。
  [[ ! -d "$destination" ]] || fail "产物路径是目录：$destination"
  mv -fh "$pending" "$destination"
  pending=
  printf '打包完成：%s\n' "$destination"
  shasum -a 256 "$destination"
}

build_macos() {
  local work="$stage/macos" config="$stage/arm64.xcconfig" app plist executable archs
  copy_sources "$project" "$work"
  printf 'ARCHS = arm64\n' > "$config"
  printf '正在编译 macOS %s (arm64)…\n' "$version"
  (cd "$work" && XCODE_XCCONFIG_FILE="$config" flutter build macos --release)
  app="$work/build/macos/Build/Products/Release/croon_client.app"
  plist="$app/Contents/Info.plist"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist")" == "$version" ]] ||
    fail "应用内的版本号不符。"
  executable="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$plist")"
  archs="$(lipo -archs "$app/Contents/MacOS/$executable")"
  [[ "$archs" == arm64 ]] || fail "预期为 arm64，实际应用架构为 $archs。"
  printf '应用架构：%s\n' "$archs"
  codesign --verify --deep --strict "$app"
  ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/macos.zip"
  unzip -tq "$stage/macos.zip"
  publish "$stage/macos.zip" "$output"
}

build_macos
