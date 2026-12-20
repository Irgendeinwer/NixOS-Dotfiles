# shellcheck shell=bash
ARTIST=$(playerctl metadata --format '{{artist}}' 2>/dev/null)
ALBUM=$(playerctl metadata --format '{{album}}' 2>/dev/null)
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
