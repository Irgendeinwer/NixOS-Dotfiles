# shellcheck shell=bash
BAT=$(cat /sys/class/power_supply/BAT*/capacity 2>/dev/null | head -n 1)
STATUS=$(cat /sys/class/power_supply/BAT*/status 2>/dev/null | head -n 1)
if [ -n "$BAT" ]; then
  [ "$STATUS" = "Charging" ] && ICON="󰂄" || ICON="󰁹"
  echo "$ICON  $BAT% ($STATUS)"
else
  echo "󰌢  $(hostname 2>/dev/null || cat /etc/hostname 2>/dev/null || uname -n)  •  x86_64"
fi
