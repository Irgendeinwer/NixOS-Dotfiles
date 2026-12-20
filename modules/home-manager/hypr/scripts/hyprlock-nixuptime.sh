# shellcheck shell=bash
GEN=$(readlink /nix/var/nix/profiles/system 2>/dev/null | grep -oE '[0-9]+' | tail -n 1)
GEN=${GEN:-"Flake"}
UPTIME=$(awk '{printf "%dh %dm", $1/3600, ($1%3600)/60}' /proc/uptime)
echo "󱄅  Gen #$GEN  •  󰅐  $UPTIME"
