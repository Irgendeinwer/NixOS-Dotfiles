# shellcheck shell=bash
LOAD=$(awk '{printf "%.2f", $1}' /proc/loadavg)
TEMP=""
for t in /sys/class/thermal/thermal_zone*/temp; do
  if [ -f "$t" ]; then
    V=$(cat "$t" 2>/dev/null || echo 0)
    if [ "$V" -gt 10000 ] 2>/dev/null; then
      TEMP="$(( V / 1000 ))°C"
      break
    fi
  fi
done
if [ -n "$TEMP" ]; then
  echo "󰻠  CPU $TEMP  •  Load $LOAD"
else
  echo "󰻠  CPU Load $LOAD"
fi
