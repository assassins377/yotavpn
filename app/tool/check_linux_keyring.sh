#!/usr/bin/env bash
# Launch with an existing profile but no Secret Service. A storage error
# must reach Dart without aborting the native process or deleting the profile.
set -euo pipefail
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
export HOME="$temp" XDG_RUNTIME_DIR="$temp" XDG_DATA_HOME="$temp/data"
export XDG_CONFIG_HOME="$temp/config" XDG_STATE_HOME="$temp/state" XDG_CACHE_HOME="$temp/cache"
export GSETTINGS_BACKEND=keyfile GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1
export NO_AT_BRIDGE=1
# No service activation directories on this private bus.
cat > "$temp/bus.conf" <<'XML'
<busconfig>
  <type>session</type>
  <listen>unix:tmpdir=/tmp</listen>
  <policy context="default">
    <allow send_destination="*"/>
    <allow receive_sender="*"/>
    <allow own="*"/>
  </policy>
</busconfig>
XML
prefs="$XDG_DATA_HOME/io.yotavpn.yotavpn/shared_preferences.json"
mkdir -p "$(dirname "$prefs")"
cat > "$prefs" <<'JSON'
{"flutter.appUpdates.v1":"{\"automatic\":false}","flutter.profiles.v1":"[{\"id\":\"keyring-test\",\"name\":\"Local\",\"type\":\"shadowsocks\",\"server\":\"192.0.2.1\",\"port\":443,\"method\":\"aes-128-gcm\"}]"}
JSON
timeout --kill-after=5s 45s xvfb-run -a dbus-run-session --config-file="$temp/bus.conf" -- bash -eu -c '
  "$@" > "$HOME/app.log" 2>&1 &
  pid=$!
  cleanup() {
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    cat "$HOME/app.log"
  }
  trap cleanup EXIT
  for ((i=0; i<300; ++i)); do
    kill -0 "$pid"
    if grep -q "libsecret_error:" "$HOME/app.log" &&
        xdotool search --onlyvisible --name "^yotavpn$" >/dev/null; then
      exit 0
    fi
    sleep 0.1
  done
  echo "Expected a visible window after the keyring error" >&2
  exit 1
' keyring-test "$@"
grep -q "keyring-test" "$prefs"
