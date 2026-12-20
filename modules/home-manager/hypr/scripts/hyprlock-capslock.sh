# shellcheck shell=bash
if grep -q 1 /sys/class/leds/*capslock*/brightness 2>/dev/null; then
  echo "󰌾  CAPS LOCK ACTIVE"
else
  echo ""
fi
