# Power menu (SUPER+M). Reuses the shared list theme with a compact 5-row override.
# Wrapped by writeShellApplication (errexit, nounset, pipefail, shellcheck).
: "${LIST_THEME:?}"

entries=(
  "󰌾  Lock"
  "󰤄  Suspend"
  "󰍃  Log out"
  "󰜉  Reboot"
  "󰐥  Power off"
)

choice=$(printf '%s\n' "${entries[@]}" |
  rofi -dmenu -i -no-custom -format i -u 4 -p "Power" -theme "$LIST_THEME" \
    -theme-str 'window { width: 420px; } listview { lines: 5; }') || exit 0

case "$choice" in
  0) loginctl lock-session ;;
  1) systemctl suspend ;;
  2) hyprshutdown --top-label "Logging out..." ;;
  3) hyprshutdown --top-label "Restarting..." --post-cmd "systemctl reboot" ;;
  4) hyprshutdown --top-label "Shutting down..." --post-cmd "systemctl poweroff" ;;
esac
