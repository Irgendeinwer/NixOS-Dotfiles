# shellcheck shell=bash
STATUS=$(playerctl status 2>/dev/null)
if [ "$STATUS" = "Playing" ]; then ICON="󰐊"; elif [ "$STATUS" = "Paused" ]; then ICON="󰏤"; else ICON="󰓛"; fi

POS_STR=$(playerctl metadata --format '{{duration(position)}} / {{duration(mpris:length)}}' 2>/dev/null || true)
POS_US=$(playerctl metadata --format '{{position}}' 2>/dev/null || echo 0)
LEN_US=$(playerctl metadata --format '{{mpris:length}}' 2>/dev/null || echo 0)

if [ -n "$POS_STR" ] && [ "$LEN_US" -gt 0 ] 2>/dev/null; then
  PCT=$(( POS_US * 100 / LEN_US ))
  [ "$PCT" -lt 0 ] && PCT=0
  [ "$PCT" -gt 100 ] && PCT=100
  BAR_LEN=8
  FILLED=$(( PCT * BAR_LEN / 100 ))
  UNFILLED=$(( BAR_LEN - FILLED ))
  [ "$FILLED" -gt 0 ] && BF=$(printf '━%.0s' $(seq 1 $FILLED)) || BF=""
  [ "$UNFILLED" -gt 0 ] && BU=$(printf '─%.0s' $(seq 1 $UNFILLED)) || BU=""
  BAR="${BF}●${BU}"
  echo "$ICON  $POS_STR  $BAR"
elif [ -n "$POS_STR" ]; then
  echo "$ICON  $POS_STR"
else
  echo "$ICON  Idle"
fi
