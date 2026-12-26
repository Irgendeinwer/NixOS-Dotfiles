# shellcheck shell=bash
WARM=0
if [ "${1:-}" = "--warm" ]; then
  WARM=1
fi

ART=$(playerctl metadata mpris:artUrl 2>/dev/null || true)
if [ -z "$ART" ]; then
  echo "$BLANK_PNG"
  exit 0
fi

# Private per-user runtime dir rather than fixed names in shared /tmp
CACHE_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
OUT="$CACHE_DIR/hyprlock-art.png"
URL_CACHE="$CACHE_DIR/hyprlock-art.url"

if [ -f "$OUT" ] && [ "$(cat "$URL_CACHE" 2>/dev/null)" = "$ART" ]; then
  echo "$OUT"
  exit 0
fi

# On the lock screen itself, never stall on network I/O or ImageMagick;
# hyprlock-cover-warm.service runs with --warm on track changes.
if [ "$WARM" -ne 1 ]; then
  echo "$BLANK_PNG"
  exit 0
fi

DL=""
TMP_OUT=""
TMP_URL=""
cleanup() {
  rm -f "$DL" "$TMP_OUT" "$TMP_URL"
}
trap cleanup EXIT

SRC=""
case "$ART" in
  http://*|https://*)
    DL="$(mktemp "$CACHE_DIR/hyprlock-art-dl.XXXXXX")"
    if curl -fsL --max-time 2 "$ART" -o "$DL" 2>/dev/null; then
      SRC="$DL"
    fi
    ;;
  file://*)
    SRC="$(python3 -c 'import sys, urllib.parse; u = urllib.parse.urlparse(sys.argv[1]); print(urllib.parse.unquote(u.path) if u.scheme == "file" and u.netloc in ("", "localhost") else "")' "$ART" 2>/dev/null || true)"
    ;;
  /*)
    SRC="$ART"
    ;;
  *)
    SRC=""
    ;;
esac
# 224px for the 112px widget, so it stays sharp scaled down
TMP_OUT="$(mktemp "$CACHE_DIR/hyprlock-art.XXXXXX")"
if [ -n "$SRC" ] && [ -f "$SRC" ] && magick "$SRC" -resize "224x224^" -gravity center -extent 224x224 "png:$TMP_OUT" 2>/dev/null; then
  TMP_URL="$(mktemp "$CACHE_DIR/hyprlock-art-url.XXXXXX")"
  printf '%s\n' "$ART" > "$TMP_URL"
  mv -f "$TMP_OUT" "$OUT"
  mv -f "$TMP_URL" "$URL_CACHE"
  TMP_OUT=""
  TMP_URL=""
else
  # Remove stale art, but do not cache failures so transient network errors retry.
  rm -f "$OUT" "$URL_CACHE"
fi

if [ -f "$OUT" ]; then
  echo "$OUT"
else
  echo "$BLANK_PNG"
  exit 1
fi
