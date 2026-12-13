#!/usr/bin/env bash
set -euo pipefail

# The display and session bus are private to the test. AppImage can start
# the real window in a child process, so match the title on this display.
exec timeout --kill-after=5s 60s xvfb-run -a dbus-run-session -- bash -eu -o pipefail -c '
  temp="$(mktemp -d)"
  export XDG_CONFIG_HOME="$temp/config"
  export XDG_DATA_HOME="$temp/data"
  export LIBGL_ALWAYS_SOFTWARE=1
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
  if [[ -n "${YOTAVPN_PREVIEW_DIR:-}" ]]; then
    mkdir -p "$YOTAVPN_PREVIEW_DIR"
    timeout 8s xdotool windowsize --sync "$window" 1200 760
    sleep 0.5
    import -window "$window" "$YOTAVPN_PREVIEW_DIR/desktop.png"
    timeout 8s xdotool windowsize --sync "$window" 390 780
    sleep 0.5
    import -window "$window" "$YOTAVPN_PREVIEW_DIR/phone-width.png"
  fi
' yotavpn-window-check "$@"
