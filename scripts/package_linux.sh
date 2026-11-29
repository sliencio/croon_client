#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
arch=$(dpkg --print-architecture)
version=$(sed -n 's/^version: \([0-9.]*\)+.*/\1/p' pubspec.yaml)
test -n "$version"
case "$arch" in
  amd64) target=x64 ;;
  arm64) target=arm64 ;;
  *) echo "Unsupported Linux architecture: $arch" >&2; exit 1 ;;
esac
bundle="build/linux/$target/release/bundle"
test -x "$bundle/croon_client"
out="$PWD/build/linux-packages"
mkdir -p "$out"
package=$(mktemp -d)
trap 'python3 -c "import pathlib, shutil, sys; shutil.rmtree(pathlib.Path(sys.argv[1]))" "$package"' EXIT

install -d "$package/DEBIAN" "$package/opt/croon" "$package/usr/bin" \
  "$package/usr/share/applications" "$package/usr/share/icons/hicolor/192x192/apps"
cp -a "$bundle/." "$package/opt/croon/"
ln -s /opt/croon/croon_client "$package/usr/bin/croon"
install -m644 android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png \
  "$package/usr/share/icons/hicolor/192x192/apps/croon.png"
cat > "$package/usr/share/applications/croon.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Croon
Comment=Play music and audiobooks from a Croon server
Exec=croon
Icon=croon
Terminal=false
Categories=AudioVideo;Audio;Player;
DESKTOP
cat > "$package/DEBIAN/control" <<CONTROL
Package: croon-client
Version: $version
Architecture: $arch
Maintainer: Croon <https://github.com/sliencio/croon_client>
Section: sound
Priority: optional
Depends: libgtk-3-0 (>= 3.22) | libgtk-3-0t64, libmpv2, libsecret-1-0, libstdc++6
Recommends: gnome-keyring
Description: Croon music and audiobook client
CONTROL
dpkg-deb --root-owner-group --build "$package" "$out/croon-client_${version}_${arch}.deb"
tar -C "$bundle" -czf "$out/croon-linux-${arch}.tar.gz" .
