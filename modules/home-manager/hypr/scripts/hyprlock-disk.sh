# shellcheck shell=bash
df -h / | awk 'NR==2 {printf "󰋊  / : %s / %s (%s)\n", $3, $2, $5}'
