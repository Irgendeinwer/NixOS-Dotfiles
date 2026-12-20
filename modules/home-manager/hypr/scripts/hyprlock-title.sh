# shellcheck shell=bash
TITLE=$(playerctl metadata --format '{{title}}' 2>/dev/null)
if [ -n "$TITLE" ]; then
  [ ${#TITLE} -gt 22 ] && TITLE="${TITLE:0:20}…"
  printf '%s\n' "$TITLE" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
else
  echo "No media playing"
fi
