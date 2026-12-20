# shellcheck shell=bash
while true; do
  playerctl --follow metadata mpris:artUrl 2>/dev/null | while IFS= read -r _; do
    "$FETCH_COVER" >/dev/null 2>&1 || true
  done
  sleep 2
done
