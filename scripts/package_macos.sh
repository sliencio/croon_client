#!/bin/bash
set -euo pipefail

usage() {
  cat <<'USAGE'
在本机打包 Croon macOS 客户端

用法：./scripts/package_macos.sh [--replace] 版本号
版本号支持 1.2.3 或 v1.2.3。产物写入本仓库的 dist/。
使用 --replace 可重打并替换同名文件。
USAGE
}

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

replace=false
if [[ "${1:-}" == --replace ]]; then
  replace=true
  shift
fi
case "${1:-}" in
  -h|--help|'') usage; exit 0 ;;
esac
[[ "$#" == 1 ]] || { usage >&2; exit 2; }
version="${1#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
  fail "版本号应为 1.2.3 或 v1.2.3（收到 $1）"
[[ "$(uname -s)" == Darwin ]] || fail "请在 macOS 上运行此脚本。"
project="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
dist="$project/dist"
output="$dist/croon-client_${version}_macos.zip"
require_tools git tar shasum flutter xcodebuild ditto unzip codesign lipo
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcodebuild -checkFirstLaunchStatus || fail "请先安装完整的 Xcode 并完成首次配置。"
[[ "$replace" == true || ! -e "$output" ]] ||
  fail "产物已存在，可用 --replace 重打：$output"

stage="$(mktemp -d "${TMPDIR:-/tmp}/croon-package.XXXXXXXX")"
pending=
cleanup() {
  if [[ -n "$pending" ]]; then rm -f -- "$pending"; fi
  rm -rf -- "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# 复制当前工作区中的源码，Flutter 或 fnpack 生成的文件只会写入临时目录。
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
  mkdir -p "$dist"
  pending="$(mktemp "$dist/.croon-package.XXXXXXXX")"
  install -m 644 "$source" "$pending"
  # 先完整写入，再在同一文件系统内发布。
  if [[ "$replace" == true ]]; then
    [[ ! -d "$destination" ]] || fail "产物路径是目录：$destination"
    mv -f "$pending" "$destination"
  else
    [[ ! -e "$destination" ]] && ln "$pending" "$destination" ||
      fail "无法写入产物，可能已有同名文件：$destination"
    rm -f -- "$pending"
  fi
  pending=
  printf '打包完成：%s\n' "$destination"
  shasum -a 256 "$destination"
}

build_macos() {
  local work="$stage/macos" app plist executable
  copy_sources "$project" "$work"
  printf '正在编译 macOS %s…\n' "$version"
  (cd "$work" && flutter build macos --release --build-name="$version")
  app="$work/build/macos/Build/Products/Release/croon_client.app"
  plist="$app/Contents/Info.plist"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist")" == "$version" ]] ||
    fail "应用内的版本号不符。"
  executable="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$plist")"
  printf '应用架构：%s\n' "$(lipo -archs "$app/Contents/MacOS/$executable")"
  codesign --verify --deep --strict "$app"
  ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/macos.zip"
  unzip -tq "$stage/macos.zip"
  publish "$stage/macos.zip" "$output"
}

build_macos
