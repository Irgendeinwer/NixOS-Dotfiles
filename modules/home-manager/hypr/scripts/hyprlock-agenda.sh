# shellcheck shell=bash
CACHE_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
STATUS_FILE="$CACHE_DIR/junix-plan-lock.txt"
if [ -s "$STATUS_FILE" ]; then
  head -n 1 "$STATUS_FILE"
else
  echo "󰄬  Clear schedule"
fi
