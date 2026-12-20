# shellcheck shell=bash
free -b | awk '/^Mem:/ {
  used = $3 / 1024 / 1024 / 1024;
  total = $2 / 1024 / 1024 / 1024;
  pct = ($3 / $2) * 100;
  printf "󰍛  %.1f / %.1f GiB (%.0f%%)\n", used, total, pct;
}'
