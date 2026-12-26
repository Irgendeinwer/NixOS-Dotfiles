# shellcheck shell=bash
ARTIST=""
ALBUM=""
IFS=$'\x1f' read -r -d '' ARTIST ALBUM < <(playerctl metadata --format "{{artist}}"$'\x1f'"{{album}}" 2>/dev/null) || true
ARTIST="${ARTIST%$'\n'}"
ALBUM="${ALBUM%$'\n'}"
ARTIST="${ARTIST//$'\n'/ }"
ALBUM="${ALBUM//$'\n'/ }"
if [ -n "$ARTIST" ] || [ -n "$ALBUM" ]; then
  if [ -n "$ARTIST" ] && [ -n "$ALBUM" ]; then
    TEXT="$ARTIST — $ALBUM"
  elif [ -n "$ARTIST" ]; then
    TEXT="$ARTIST"
  else
    TEXT="$ALBUM"
  fi
  [ ${#TEXT} -gt 27 ] && TEXT="${TEXT:0:25}…"
  printf '%s\n' "$TEXT" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
else
  echo "Playerctl idle"
fi
