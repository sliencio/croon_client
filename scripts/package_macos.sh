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
[[ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null)" == 1 ]] ||
  fail "此脚本仅用于在 Apple 芯片 Mac 上打包。"
if [[ "$(uname -m)" != arm64 ]]; then
  exec /usr/bin/arch -arm64 /bin/bash "${BASH_SOURCE[0]}" "$@"
fi
project="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
version="$(awk '$1 == "version:" { print $2; exit }' "$project/pubspec.yaml")"
version="${version%%+*}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] ||
  fail "无法从 pubspec.yaml 读取应用版本。"
# 产物留在项目内，直接双击或 open 就能运行，不用再解压。
output="$project/dist/macos/croon_client.app"
[[ ! -e "$output" || -d "$output/Contents" ]] || fail "产物路径不是应用包：$output"

# Finder 启动的 Terminal 可能没有加载 Flutter 的 PATH。
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/development/flutter/bin:$HOME/flutter/bin"
require_tools flutter xcodebuild ditto codesign lipo
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcodebuild -checkFirstLaunchStatus || fail "请先安装完整的 Xcode 并完成首次配置。"

stage="$(mktemp -d "${TMPDIR:-/tmp}/croon-package.XXXXXXXX")"
cleanup() {
  rm -rf -- "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

compile_macos() (
  cd "$project" || exit 1
  FLUTTER_MACOS_ARM64_ONLY=true XCODE_XCCONFIG_FILE="$1" flutter build macos --release
)

build_macos() {
  local config="$stage/arm64.xcconfig" app plist executable archs
  # Flutter targets ARM64 directly, and Xcode excludes Intel for all dependencies.
  printf 'ARCHS = arm64\nEXCLUDED_ARCHS = x86_64\n' > "$config"
  printf '正在编译 macOS %s (arm64)…\n' "$version"
  # 直接在项目里编译，复用 Flutter/Xcode 的增量缓存，比复制到临时目录快得多。
  if ! compile_macos "$config" 2>&1 | tee "$stage/build.log"; then
    # Flutter 升级后 Xcode 可能继续使用旧头文件生成的预编译模块。
    local modules="$project/build/macos/Build/Intermediates.noindex/SwiftExplicitPrecompiledModules"
    if ! grep -Eq 'FlutterMacOS[.]framework/Headers/.*has been modified since the module file .*SwiftExplicitPrecompiledModules/FlutterMacOS-.*[.]pcm' "$stage/build.log"; then
      return 1
    fi
    printf 'Flutter 头文件已更新，正在重建 macOS 预编译模块并重试…\n'
    rm -f -- "$modules"/FlutterMacOS-*.pcm
    compile_macos "$config"
  fi
  app="$project/build/macos/Build/Products/Release/croon_client.app"
  plist="$app/Contents/Info.plist"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist")" == "$version" ]] ||
    fail "应用内的版本号不符。"
  executable="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$plist")"
  archs="$(lipo -archs "$app/Contents/MacOS/$executable")"
  [[ "$archs" == arm64 ]] || fail "预期为 arm64，实际应用架构为 $archs。"
  printf '应用架构：%s\n' "$archs"
  codesign --verify --deep --strict "$app"
  # 只复制 .app，不压缩 zip；先删旧包，避免覆盖正在运行的残留文件。
  mkdir -p "$(dirname "$output")"
  rm -rf -- "$output"
  ditto "$app" "$output"
  printf '打包完成：%s\n' "$output"
  printf '直接运行：open "%s"\n' "$output"
}

build_macos
