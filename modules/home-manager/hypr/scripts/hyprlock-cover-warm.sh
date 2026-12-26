# shellcheck shell=bash
while true; do
  playerctl --follow metadata mpris:artUrl 2>/dev/null | while IFS= read -r _; do
    if ! "$FETCH_COVER" --warm >/dev/null 2>&1; then
      sleep 5
      "$FETCH_COVER" --warm >/dev/null 2>&1 || true
    fi
  done
  sleep 2
done
