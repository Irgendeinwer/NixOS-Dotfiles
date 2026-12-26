# Window switcher (ALT+TAB). Rofi's own window mode looks icons up by
# lowercased app_id in the icon theme only, with no desktop-file
# fallback, so apps whose desktop entry names a different icon
# (Signal, Zen, ...) show up iconless there. This feeds dmenu mode
# with the icon from each window's desktop entry instead, which is
# the same source drun uses, so the two always agree.
# Wrapped by writeShellApplication (errexit, nounset, pipefail, shellcheck).
: "${LIST_THEME:?}"

icon_for() {
  # Echo the Icon= value of the desktop file for app_id $1. Falls back
  # to the lowercased app_id, which the icon theme may still know
  # under that name even without a matching desktop file.
  local class="$1" lower dir name file icon=""
  lower=$(printf '%s' "$class" | tr '[:upper:]' '[:lower:]')

  local -a data_dirs=()
  IFS=: read -r -a data_dirs <<<"${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
  local -a bases=("${XDG_DATA_HOME:-$HOME/.local/share}" "${data_dirs[@]}")

  # Desktop file named after the app_id, like drun expects.
  for dir in "${bases[@]}"; do
    for name in "$class" "$lower"; do
      file="$dir/applications/$name.desktop"
      if [ -f "$file" ]; then
        icon=$(sed -n '/^Icon=/{s/^Icon=//p;q}' "$file")
        break 2
      fi
    done
  done

  # No such file: match on StartupWMClass instead.
  if [ -z "$icon" ]; then
    for dir in "${bases[@]}"; do
      for file in "$dir"/applications/*.desktop; do
        [ -f "$file" ] || continue
        if grep -qxF "StartupWMClass=$class" "$file" ||
          grep -qxF "StartupWMClass=$lower" "$file"; then
          icon=$(sed -n '/^Icon=/{s/^Icon=//p;q}' "$file")
          break 2
        fi
      done
    done
  fi

  printf '%s' "${icon:-$lower}"
}

clients=$(hyprctl clients -j)

declare -a addrs=() texts=() icons=()
declare -A icon_cache=()

# Most recently focused first: focusHistoryID 0 is the active window,
# counting up by last focus; never-focused windows report -1, send
# those last. NUL delimiters avoid @tsv backslash escaping and keep
# arbitrary titles/classes intact.
while IFS= read -r -d '' addr && IFS= read -r -d '' class && IFS= read -r -d '' display; do
  addrs+=("$addr")
  texts+=("$display")
  if [ -z "$class" ]; then
    icons+=("")
  elif [[ -v icon_cache["$class"] ]]; then
    icons+=("${icon_cache["$class"]}")
  else
    icon=$(icon_for "$class")
    icon_cache["$class"]="$icon"
    icons+=("$icon")
  fi
done < <(
  printf '%s' "$clients" | jq -j '
    def esc: gsub("&"; "&amp;") | gsub("<"; "&lt;") | gsub(">"; "&gt;");
    def flat: gsub("[\\t\\n\\r]"; " ");
    sort_by(if (.focusHistoryID // -1) < 0 then 1048576 else .focusHistoryID end)
    | .[]
    | ((.class // "") | flat) as $cls
    | ((.title // "") | flat) as $ttl
    | (if $ttl != "" then $ttl else (if $cls != "" then $cls else "window" end) end) as $label
    | (if ($cls != "" and (($label | ascii_downcase | contains($cls | ascii_downcase)) | not))
       then ($label | esc) + "  <span alpha=\u002755%\u0027 size=\u0027small\u0027>· " + ($cls | esc) + "</span>"
       else ($label | esc)
       end) as $display
    | ((.address // "") | flat), "\u0000", $cls, "\u0000", $display, "\u0000"'
)

[ "${#addrs[@]}" -gt 0 ] || exit 0

rofi_args=(-dmenu -i -no-custom -markup-rows -show-icons -format i -p "Windows" -theme "$LIST_THEME")
# Preselect the previously used window, so Enter switches straight back.
if [ "${#addrs[@]}" -gt 1 ]; then
  rofi_args+=(-selected-row 1)
fi

# The icon metadata is null-separated, which shell strings cannot
# hold, so entries are assembled while printing.
selected=$(
  for i in "${!addrs[@]}"; do
    printf '%s' "${texts[$i]}"
    if [ -n "${icons[$i]}" ]; then
      printf '\000icon\037%s' "${icons[$i]}"
    fi
    printf '\n'
  done | rofi "${rofi_args[@]}"
) || exit 0

[[ "$selected" =~ ^[0-9]+$ ]] && ((selected < ${#addrs[@]})) || exit 0
addr="${addrs[$selected]}"
[[ "$addr" =~ ^0x[0-9a-fA-F]+$ ]] || exit 0
hyprctl dispatch "hl.dsp.focus({ window = 'address:$addr' })"
