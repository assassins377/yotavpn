#!/usr/bin/env bash
# Run from app/ after building the Linux x64 release bundle.
set -euo pipefail
# Package metadata and installed directories must be readable by other users.
umask 022

version="$(sed -nE 's/^version: ([0-9]+\.[0-9]+\.[0-9]+)\+[0-9]+$/\1/p' pubspec.yaml)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
bundle=build/linux/x64/release/bundle
test -x "$bundle/yotavpn"
test -s "$bundle/lib/libyotacore.so"
test -x "$bundle/lib/yotavpn-tun"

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
if [[ -f "$installed_bundle/yotavpnd" ]]; then
  chmod 0755 "$installed_bundle/yotavpnd"
  ln -s /opt/yotavpn/yotavpnd "$package/usr/bin/yotavpnd"
fi
if [[ -f "$installed_bundle/yotavpn.service" && -f "$installed_bundle/yotavpn.socket" ]]; then
  install -d "$package/usr/lib/systemd/user"
  install -m 0644 "$installed_bundle/yotavpn.service" "$installed_bundle/yotavpn.socket" \
    "$package/usr/lib/systemd/user/"
fi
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
Depends: libc6 (>= 2.39), libgtk-3-0t64, libsecret-1-0, libstdc++6, liblzma5, libegl1, libgl1, libgles2, libjsoncpp25, passwd, libcap2-bin
Recommends: gnome-keyring
Description: Cross-platform VPN client based on sing-box
CONTROL

tar -C "$package/opt" -czf "dist/$asset.tar.gz" yotavpn

install -Dm0700 "$installed_bundle/lib/yotavpn-tun" "$package/usr/libexec/yotavpn/yotavpn-tun"
rm "$installed_bundle/lib/yotavpn-tun"
cat > "$package/DEBIAN/postinst" <<'POSTINST'
#!/bin/sh
set -e

if [ "$1" = configure ]; then
  program=/usr/libexec/yotavpn/yotavpn-tun
  getent group yotavpn >/dev/null || groupadd --system yotavpn
  chown root:yotavpn "$program"
  chmod 0750 "$program"
  setcap cap_net_admin=ep "$program"
  daemon=/opt/yotavpn/yotavpnd
  if [ -f "$daemon" ]; then
    chmod 0755 "$daemon"
    setcap cap_net_admin,cap_net_raw=ep "$daemon"
  fi
fi
POSTINST
chmod 0755 "$package/DEBIAN/postinst"
dpkg-deb --build --root-owner-group "$package" "dist/$asset.deb"
