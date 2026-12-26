# shellcheck shell=bash
META=$(playerctl metadata --format "{{status}}"$'\x1f'"{{duration(position)}}"$'\x1f'"{{duration(mpris:length)}}"$'\x1f'"{{position}}"$'\x1f'"{{mpris:length}}" 2>/dev/null || true)
IFS=$'\x1f' read -r STATUS POS_STR LEN_STR POS_US LEN_US <<< "$META"
if [ -z "$STATUS" ]; then
  STATUS=$(playerctl status 2>/dev/null || true)
fi

if [ "$STATUS" = "Playing" ]; then ICON="󰐊"; elif [ "$STATUS" = "Paused" ]; then ICON="󰏤"; else ICON="󰓛"; fi

TIME_STR=""
if [ -n "$POS_STR" ] && [ -n "$LEN_STR" ]; then
  TIME_STR="$POS_STR / $LEN_STR"
elif [ -n "$POS_STR" ]; then
  TIME_STR="$POS_STR"
fi

if [ -n "$STATUS" ] && [ -n "$TIME_STR" ] && [[ "${POS_US:-0}" =~ ^-?[0-9]+$ ]] && [[ "${LEN_US:-0}" =~ ^[0-9]+$ ]] && [ "${LEN_US:-0}" -gt 0 ]; then
  PCT=$(( ${POS_US:-0} * 100 / LEN_US ))
  [ "$PCT" -lt 0 ] && PCT=0
  [ "$PCT" -gt 100 ] && PCT=100
  BAR_LEN=8
  FILLED=$(( PCT * BAR_LEN / 100 ))
  UNFILLED=$(( BAR_LEN - FILLED ))
  [ "$FILLED" -gt 0 ] && BF=$(printf '━%.0s' $(seq 1 $FILLED)) || BF=""
  [ "$UNFILLED" -gt 0 ] && BU=$(printf '─%.0s' $(seq 1 $UNFILLED)) || BU=""
  BAR="${BF}●${BU}"
  echo "$ICON  $TIME_STR  $BAR"
elif [ -n "$STATUS" ] && [ -n "$TIME_STR" ]; then
  echo "$ICON  $TIME_STR"
else
  echo "$ICON  Idle"
fi
