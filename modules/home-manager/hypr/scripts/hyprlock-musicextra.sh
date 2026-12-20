# shellcheck shell=bash
if [ "$(pamixer --get-mute 2>/dev/null)" = "true" ]; then
  VOL="󰝟 Muted"
else
  V=$(pamixer --get-volume 2>/dev/null || echo 0)
  VOL="󰕾 ${V}%"
fi
PLAYER=$(playerctl metadata --format '{{playerName}}' 2>/dev/null)
PLAYER=${PLAYER:-"Media"}
echo "$PLAYER  •  $VOL"
