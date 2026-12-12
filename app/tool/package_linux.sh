#!/usr/bin/env bash
# Run from app/ after building the Linux x64 release bundle.
set -euo pipefail

version="$(sed -nE 's/^version: ([0-9]+\.[0-9]+\.[0-9]+)\+[0-9]+$/\1/p' pubspec.yaml)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
bundle=build/linux/x64/release/bundle
test -x "$bundle/yotavpn"
test -s "$bundle/lib/libyotacore.so"

app_id=io.yotavpn.yotavpn
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
package="$temp/package"
installed_bundle="$package/opt/yotavpn"
asset="yotavpn-$version-linux-x64"

mkdir -p dist "$installed_bundle" "$package/DEBIAN" "$package/usr/bin" \
  "$package/usr/share/applications" "$package/usr/share/icons"
cp -a "$bundle/." "$installed_bundle/"
mv "$installed_bundle/share/applications" "$temp/applications"
cp -a "$installed_bundle/share/icons/." "$package/usr/share/icons/"
ln -s /opt/yotavpn/yotavpn "$package/usr/bin/yotavpn"
sed 's|^Exec=.*|Exec=/opt/yotavpn/yotavpn|' "$temp/applications/$app_id.desktop" \
  > "$package/usr/share/applications/$app_id.desktop"
desktop-file-validate "$package/usr/share/applications/$app_id.desktop"

cat > "$package/DEBIAN/control" <<CONTROL
Package: yotavpn
Version: $version
Architecture: amd64
Section: net
Priority: optional
Maintainer: YotaVPN <assassins377@users.noreply.github.com>
Depends: libc6 (>= 2.39), libgtk-3-0t64, libsecret-1-0, libstdc++6, liblzma5, libegl1, libgl1, libjsoncpp25
Recommends: gnome-keyring
Description: Cross-platform VPN client based on sing-box
CONTROL

dpkg-deb --build --root-owner-group "$package" "dist/$asset.deb"
tar -C "$package/opt" -czf "dist/$asset.tar.gz" yotavpn
