# shellcheck shell=bash
KERNEL=$(uname -r | cut -d'-' -f1)
echo "󱄅  NixOS  •  Linux $KERNEL"
