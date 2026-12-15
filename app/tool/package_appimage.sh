#!/usr/bin/env bash
# Run from app/ with the Linux tar.gz produced by package_linux.sh.
set -euo pipefail

if [[ $# -ne 1 || "$1" != *.tar.gz || ! -s "$1" ]]; then
  echo "Usage: bash tool/package_appimage.sh dist/yotavpn-VERSION-linux-x64.tar.gz" >&2
  exit 2
fi

archive="$1"
output="${archive%.tar.gz}.AppImage"
app_id=io.yotavpn.yotavpn
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
appdir="$temp/YotaVPN.AppDir"

mkdir -p "$appdir/usr/lib" "$appdir/usr/bin"
tar -xzf "$archive" -C "$appdir/usr/lib"
test -x "$appdir/usr/lib/yotavpn/yotavpn"
test -s "$appdir/usr/lib/yotavpn/lib/libyotacore.so"
test -x "$appdir/usr/lib/yotavpn/lib/yotavpn-tun"
ln -s ../lib/yotavpn/yotavpn "$appdir/usr/bin/yotavpn"
install -m 0644 "$appdir/usr/lib/yotavpn/share/icons/hicolor/256x256/apps/$app_id.png" "$appdir/$app_id.png"
ln -s "$app_id.png" "$appdir/.DirIcon"
install -Dm0644 ../LICENSE "$appdir/usr/share/licenses/yotavpn/LICENSE"
sed 's/@YOTAVPN_DESKTOP_EXEC@/yotavpn/' "linux/$app_id.desktop.in" > "$appdir/$app_id.desktop"
desktop-file-validate "$appdir/$app_id.desktop"

cat > "$appdir/AppRun" <<'APPRUN'
#!/bin/sh
set -eu
appdir="$(dirname -- "$0")"
exec "$appdir/usr/bin/yotavpn" "$@"
APPRUN
chmod 0755 "$appdir/AppRun"

curl --fail --silent --show-error --location --retry 3 \
  https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-x86_64.AppImage \
  --output "$temp/appimagetool.AppImage"
curl --fail --silent --show-error --location --retry 3 \
  https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64 \
  --output "$temp/runtime-x86_64"
(
  cd "$temp"
  sha256sum -c <<'CHECKSUMS'
ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0  appimagetool.AppImage
2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d  runtime-x86_64
CHECKSUMS
)
chmod 0755 "$temp/appimagetool.AppImage"
ARCH=x86_64 "$temp/appimagetool.AppImage" --appimage-extract-and-run \
  --runtime-file "$temp/runtime-x86_64" "$appdir" "$output"
test -s "$output"
