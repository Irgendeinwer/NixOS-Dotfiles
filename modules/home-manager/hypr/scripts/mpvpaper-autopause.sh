# shellcheck shell=bash
: "${MPV_SOCK:?}"
: "${HYPRCTL:?}"
: "${JQ:?}"
: "${SOCAT:?}"
: "${ID_BIN:?}"

LAST_STATE="unknown"

# Ensure the cache directory exists so mpv can create the socket
mkdir -p "$(dirname "$MPV_SOCK")"

update_state() {
  if [ ! -S "$MPV_SOCK" ]; then return; fi

  WINDOWS=$("$HYPRCTL" activeworkspace -j 2>/dev/null | "$JQ" -r '.windows // empty' 2>/dev/null || true)
  case "$WINDOWS" in
    ""|*[!0-9]*) return ;;
  esac

  if [ "$WINDOWS" -gt 0 ] && [ "$LAST_STATE" != "paused" ]; then
    echo '{"command": ["set_property", "pause", true]}' | "$SOCAT" - UNIX-CONNECT:"$MPV_SOCK" >/dev/null 2>&1 || true
    LAST_STATE="paused"
  elif [ "$WINDOWS" -eq 0 ] && [ "$LAST_STATE" != "playing" ]; then
    echo '{"command": ["set_property", "pause", false]}' | "$SOCAT" - UNIX-CONNECT:"$MPV_SOCK" >/dev/null 2>&1 || true
    LAST_STATE="playing"
  fi
}

while true; do
  RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$("$ID_BIN" -u)}"
  HYPR_SIG="${HYPRLAND_INSTANCE_SIGNATURE:-$(ls -t "$RUNTIME_DIR/hypr/" 2>/dev/null | head -n 1)}"
  HYPR_SOCKET="$RUNTIME_DIR/hypr/$HYPR_SIG/.socket2.sock"

  if [ ! -S "$HYPR_SOCKET" ] || [ ! -S "$MPV_SOCK" ]; then
    sleep 2
    continue
  fi

  update_state

  # Listen to Hyprland events
  "$SOCAT" -u UNIX-CONNECT:"$HYPR_SOCKET" - | while read -r line; do
    case "$line" in
      openwindow*|closewindow*|workspace*|movewindow*)
        update_state
        ;;
    esac
  done

  sleep 1
done
