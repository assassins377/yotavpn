#!/usr/bin/env bash
set -euo pipefail

# Test native bundles and packages directly. AppImage wraps a child process.
if [[ $# == 1 ]]; then
  bash "$(dirname "$0")/check_linux_keyring.sh" "$1"
fi

# The display and session bus are private to the test. AppImage can start
# the real window in a child process, so match the title on this display.
exec timeout --kill-after=5s 60s xvfb-run -a dbus-run-session -- bash -eu -o pipefail -c '
  temp="$(mktemp -d)"
  export XDG_CONFIG_HOME="$temp/config"
  export XDG_DATA_HOME="$temp/data"
  export LIBGL_ALWAYS_SOFTWARE=1
  export GDK_BACKEND=x11
  export GDK_SCALE=1
  "$@" > "$temp/yotavpn.log" 2>&1 &
  pid=$!
  cleanup() {
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    cat "$temp/yotavpn.log"
    rm -rf "$temp"
  }
  trap cleanup EXIT

  window="$(timeout 35s xdotool search --sync --onlyvisible --name "^yotavpn$")"
  kill -0 "$pid"
  geometry="$(xdotool getwindowgeometry --shell "$window")"
  if ! grep -qx "WIDTH=420" <<< "$geometry" || ! grep -qx "HEIGHT=620" <<< "$geometry"; then
    printf "%s\n" "Expected a 420x620 client area:" "$geometry" >&2
    exit 1
  fi
  if [[ -n "${YOTAVPN_PREVIEW_DIR:-}" ]]; then
    mkdir -p "$YOTAVPN_PREVIEW_DIR"
    sleep 0.5
    import -window "$window" "$YOTAVPN_PREVIEW_DIR/desktop.png"
  fi
' yotavpn-window-check "$@"
