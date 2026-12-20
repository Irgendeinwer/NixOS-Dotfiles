# shellcheck shell=bash
set -euo pipefail

: "${DEFAULT_XDG_CONFIG:?}"
: "${DANKCAL_DEFAULTS_FILE:?}"
: "${DANKCAL_ENFORCED_FILE:?}"

cfg_dir="${XDG_CONFIG_HOME:-$DEFAULT_XDG_CONFIG}/dankcal"
cfg_file="$cfg_dir/ui-settings.json"
install -d -m 0700 "$cfg_dir"

existing_tmp="$(mktemp "$cfg_dir/.ui-settings-existing.XXXXXX")"
tmp="$(mktemp "$cfg_dir/.ui-settings.json.XXXXXX")"
trap 'rm -f "$existing_tmp" "$tmp"' EXIT

if [ -f "$cfg_file" ] && [ ! -L "$cfg_file" ]; then
  if ! jq -ce 'if type == "object" then . else {} end' "$cfg_file" > "$existing_tmp" 2>/dev/null; then
    printf '{}\n' > "$existing_tmp"
  fi
else
  printf '{}\n' > "$existing_tmp"
fi

chmod 0600 "$tmp"
jq -n \
  --slurpfile defaults "$DANKCAL_DEFAULTS_FILE" \
  --slurpfile existing "$existing_tmp" \
  --slurpfile enforced "$DANKCAL_ENFORCED_FILE" \
  '($defaults[0] * $existing[0] * $enforced[0])' > "$tmp"
[ ! -L "$cfg_file" ] || rm -f "$cfg_file"
mv -f "$tmp" "$cfg_file"
