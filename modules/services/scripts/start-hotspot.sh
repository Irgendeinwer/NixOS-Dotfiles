# shellcheck shell=bash
set -euo pipefail
umask 077

: "${SSID:?}"
: "${WIFI_IFACE:?}"
: "${INTERNET_IFACE:?}"
: "${RUNTIME_DIRECTORY:?}"
PASSWORD_FILE="${PASSWORD_FILE:-}"
PASSWORD="${PASSWORD:-}"

if [ -n "$PASSWORD_FILE" ]; then
  PASS="$(cat "$PASSWORD_FILE")"
else
  PASS="$PASSWORD"
fi
if [ -z "$PASS" ]; then
  echo "hotspot: error: passphrase must not be empty" >&2
  exit 1
fi
case "$PASS$SSID$WIFI_IFACE$INTERNET_IFACE" in
  *$'\n'*)
    echo "hotspot: error: SSID, passphrase, and interface names must not contain newlines" >&2
    exit 1
    ;;
esac
cfg_file="$(mktemp "$RUNTIME_DIRECTORY/create_ap.XXXXXX")"
trap 'rm -f "$cfg_file"' EXIT
printf '%s\n' \
  'SHARE_METHOD=nat' \
  'IEEE80211N=1' \
  'IEEE80211AC=1' \
  'HT_CAPAB=[HT40+][SHORT-GI-20][SHORT-GI-40]' \
  'VHT_CAPAB=[MAX-A-MPDU-LEN-EXP-7][VHT80][SHORT-GI-80][RX-STBC1]' \
  'FREQ_BAND=5' \
  'CHANNEL=36' \
  "WIFI_IFACE=$WIFI_IFACE" \
  "INTERNET_IFACE=$INTERNET_IFACE" \
  "SSID=$SSID" \
  "PASSPHRASE=$PASS" > "$cfg_file"
create_ap --config "$cfg_file" &
ap_pid=$!
trap 'kill -TERM "$ap_pid" 2>/dev/null || true; wait "$ap_pid" 2>/dev/null || true' TERM INT
wait "$ap_pid"
