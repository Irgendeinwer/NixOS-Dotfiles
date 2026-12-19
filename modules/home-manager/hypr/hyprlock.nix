{
  config,
  inputs,
  lib,
  osConfig ? null,
  pkgs,
  ...
}:
let
  # Same gate as hyprland.nix: skip when another compositor is in use
  hyprlandEnabled =
    if osConfig != null then (osConfig.custom.desktop.hyprland.enable or false) else true;
  plannerEnabled =
    if osConfig != null then
      (osConfig.custom.desktop.planner.enable or false)
    else
      (config.custom.desktop.planner.enable or true);
  p = config.custom.theme.palette;
  inherit (import ../../theme/lib.nix { inherit lib; }) hex rgb rgba;

  # 1x1 transparent PNG fallback
  blankPng = pkgs.runCommand "blank.png" { } ''
    echo -n 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=' | base64 -d > $out
  '';

  # Cover art, normalized to a square. The image widget scales art to
  # fill its square box, so wide art (video thumbnails) overflows the
  # media hub; center-crop to a square once per track instead.
  fetchCover = pkgs.writeShellScript "hyprlock-cover" ''
    ART=$(${pkgs.playerctl}/bin/playerctl metadata mpris:artUrl 2>/dev/null || true)
    if [ -z "$ART" ]; then
      echo "${blankPng}"
      exit 0
    fi

    # Private per-user runtime dir rather than fixed names in shared /tmp
    CACHE_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(${pkgs.coreutils}/bin/id -u)}"
    OUT="$CACHE_DIR/hyprlock-art.png"
    URL_CACHE="$CACHE_DIR/hyprlock-art.url"

    if [ ! -f "$OUT" ] || [ "$(${pkgs.coreutils}/bin/cat "$URL_CACHE" 2>/dev/null)" != "$ART" ]; then
      DL=""
      TMP_OUT=""
      TMP_URL=""
      cleanup() {
        ${pkgs.coreutils}/bin/rm -f "$DL" "$TMP_OUT" "$TMP_URL"
      }
      trap cleanup EXIT

      SRC=""
      case "$ART" in
        http://*|https://*)
          DL="$(${pkgs.coreutils}/bin/mktemp "$CACHE_DIR/hyprlock-art-dl.XXXXXX")"
          if ${pkgs.curl}/bin/curl -fsL --max-time 2 "$ART" -o "$DL" 2>/dev/null; then
            SRC="$DL"
          fi
          ;;
        file://*)
          SRC="$(${pkgs.python3}/bin/python3 -c 'import sys, urllib.parse; u = urllib.parse.urlparse(sys.argv[1]); print(urllib.parse.unquote(u.path) if u.scheme == "file" and u.netloc in ("", "localhost") else "")' "$ART" 2>/dev/null || true)"
          ;;
        /*)
          SRC="$ART"
          ;;
        *)
          SRC=""
          ;;
      esac
      # 224px for the 112px widget, so it stays sharp scaled down
      TMP_OUT="$(${pkgs.coreutils}/bin/mktemp "$CACHE_DIR/hyprlock-art.XXXXXX")"
      if [ -n "$SRC" ] && [ -f "$SRC" ] && ${pkgs.imagemagick}/bin/magick "$SRC" -resize "224x224^" -gravity center -extent 224x224 "png:$TMP_OUT" 2>/dev/null; then
        TMP_URL="$(${pkgs.coreutils}/bin/mktemp "$CACHE_DIR/hyprlock-art-url.XXXXXX")"
        printf '%s\n' "$ART" > "$TMP_URL"
        ${pkgs.coreutils}/bin/mv -f "$TMP_OUT" "$OUT"
        ${pkgs.coreutils}/bin/mv -f "$TMP_URL" "$URL_CACHE"
        TMP_OUT=""
        TMP_URL=""
      else
        # Remove stale art, but do not cache failures so transient network errors retry.
        ${pkgs.coreutils}/bin/rm -f "$OUT" "$URL_CACHE"
      fi
    fi

    if [ -f "$OUT" ]; then
      echo "$OUT"
    else
      echo "${blankPng}"
    fi
  '';

  # Song Title
  musicTitle = pkgs.writeShellScript "hyprlock-title" ''
    TITLE=$(${pkgs.playerctl}/bin/playerctl metadata --format '{{title}}' 2>/dev/null)
    if [ -n "$TITLE" ]; then
      [ ''${#TITLE} -gt 22 ] && TITLE="''${TITLE:0:20}…"
      printf '%s\n' "$TITLE" | ${pkgs.gnused}/bin/sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
    else
      echo "No media playing"
    fi
  '';

  # Artist & Album
  musicSub = pkgs.writeShellScript "hyprlock-sub" ''
    ARTIST=$(${pkgs.playerctl}/bin/playerctl metadata --format '{{artist}}' 2>/dev/null)
    ALBUM=$(${pkgs.playerctl}/bin/playerctl metadata --format '{{album}}' 2>/dev/null)
    if [ -n "$ARTIST" ] || [ -n "$ALBUM" ]; then
      if [ -n "$ARTIST" ] && [ -n "$ALBUM" ]; then
        TEXT="$ARTIST — $ALBUM"
      elif [ -n "$ARTIST" ]; then
        TEXT="$ARTIST"
      else
        TEXT="$ALBUM"
      fi
      [ ''${#TEXT} -gt 27 ] && TEXT="''${TEXT:0:25}…"
      printf '%s\n' "$TEXT" | ${pkgs.gnused}/bin/sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
    else
      echo "Playerctl idle"
    fi
  '';

  # Progress Bar & Time
  musicStatus = pkgs.writeShellScript "hyprlock-status" ''
    STATUS=$(${pkgs.playerctl}/bin/playerctl status 2>/dev/null)
    if [ "$STATUS" = "Playing" ]; then ICON="󰐊"; elif [ "$STATUS" = "Paused" ]; then ICON="󰏤"; else ICON="󰓛"; fi

    POS_STR=$(${pkgs.playerctl}/bin/playerctl metadata --format '{{duration(position)}} / {{duration(mpris:length)}}' 2>/dev/null || true)
    POS_US=$(${pkgs.playerctl}/bin/playerctl metadata --format '{{position}}' 2>/dev/null || echo 0)
    LEN_US=$(${pkgs.playerctl}/bin/playerctl metadata --format '{{mpris:length}}' 2>/dev/null || echo 0)

    if [ -n "$POS_STR" ] && [ "$LEN_US" -gt 0 ] 2>/dev/null; then
      PCT=$(( POS_US * 100 / LEN_US ))
      [ "$PCT" -lt 0 ] && PCT=0
      [ "$PCT" -gt 100 ] && PCT=100
      BAR_LEN=8
      FILLED=$(( PCT * BAR_LEN / 100 ))
      UNFILLED=$(( BAR_LEN - FILLED ))
      [ "$FILLED" -gt 0 ] && BF=$(printf '━%.0s' $(seq 1 $FILLED)) || BF=""
      [ "$UNFILLED" -gt 0 ] && BU=$(printf '─%.0s' $(seq 1 $UNFILLED)) || BU=""
      BAR="''${BF}●''${BU}"
      echo "$ICON  $POS_STR  $BAR"
    elif [ -n "$POS_STR" ]; then
      echo "$ICON  $POS_STR"
    else
      echo "$ICON  Idle"
    fi
  '';

  # Player & Audio Output Volume
  musicExtra = pkgs.writeShellScript "hyprlock-musicextra" ''
    if [ "$(${pkgs.pamixer}/bin/pamixer --get-mute 2>/dev/null)" = "true" ]; then
      VOL="󰝟 Muted"
    else
      V=$(${pkgs.pamixer}/bin/pamixer --get-volume 2>/dev/null || echo 0)
      VOL="󰕾 ''${V}%"
    fi
    PLAYER=$(${pkgs.playerctl}/bin/playerctl metadata --format '{{playerName}}' 2>/dev/null)
    PLAYER=''${PLAYER:-"Media"}
    echo "$PLAYER  •  $VOL"
  '';

  # CPU Temp & Load (<0.1ms via /sys & /proc)
  cpuScript = pkgs.writeShellScript "hyprlock-cpu" ''
    LOAD=$(${pkgs.gawk}/bin/awk '{printf "%.2f", $1}' /proc/loadavg)
    TEMP=""
    for t in /sys/class/thermal/thermal_zone*/temp; do
      if [ -f "$t" ]; then
        V=$(${pkgs.coreutils}/bin/cat "$t" 2>/dev/null || echo 0)
        if [ "$V" -gt 10000 ] 2>/dev/null; then
          TEMP="$(( V / 1000 ))°C"
          break
        fi
      fi
    done
    if [ -n "$TEMP" ]; then
      echo "󰻠  CPU $TEMP  •  Load $LOAD"
    else
      echo "󰻠  CPU Load $LOAD"
    fi
  '';

  # Instant Memory (GiB & %)
  memScript = pkgs.writeShellScript "hyprlock-mem" ''
    ${pkgs.procps}/bin/free -b | ${pkgs.gawk}/bin/awk '/^Mem:/ {
      used = $3 / 1024 / 1024 / 1024;
      total = $2 / 1024 / 1024 / 1024;
      pct = ($3 / $2) * 100;
      printf "󰍛  %.1f / %.1f GiB (%.0f%%)\n", used, total, pct;
    }'
  '';

  # Root Disk Usage
  diskScript = pkgs.writeShellScript "hyprlock-disk" ''
    ${pkgs.coreutils}/bin/df -h / | ${pkgs.gawk}/bin/awk 'NR==2 {printf "󰋊  / : %s / %s (%s)\n", $3, $2, $5}'
  '';

  # NixOS Gen & Uptime
  nixUptimeScript = pkgs.writeShellScript "hyprlock-nixuptime" ''
    GEN=$(${pkgs.coreutils}/bin/readlink /nix/var/nix/profiles/system 2>/dev/null | ${pkgs.gnugrep}/bin/grep -oE '[0-9]+' | ${pkgs.coreutils}/bin/tail -n 1)
    GEN=''${GEN:-"Flake"}
    UPTIME=$(${pkgs.gawk}/bin/awk '{printf "%dh %dm", $1/3600, ($1%3600)/60}' /proc/uptime)
    echo "󱄅  Gen #$GEN  •  󰅐  $UPTIME"
  '';

  # Top-Left: Distro & Kernel
  topLeftScript = pkgs.writeShellScript "hyprlock-topleft" ''
    KERNEL=$(${pkgs.coreutils}/bin/uname -r | ${pkgs.coreutils}/bin/cut -d'-' -f1)
    echo "󱄅  NixOS  •  Linux $KERNEL"
  '';

  # Top-Right: Battery (if Laptop) or Hostname & Arch
  topRightScript = pkgs.writeShellScript "hyprlock-topright" ''
    BAT=$(${pkgs.coreutils}/bin/cat /sys/class/power_supply/BAT*/capacity 2>/dev/null | ${pkgs.coreutils}/bin/head -n 1)
    STATUS=$(${pkgs.coreutils}/bin/cat /sys/class/power_supply/BAT*/status 2>/dev/null | ${pkgs.coreutils}/bin/head -n 1)
    if [ -n "$BAT" ]; then
      [ "$STATUS" = "Charging" ] && ICON="󰂄" || ICON="󰁹"
      echo "$ICON  $BAT% ($STATUS)"
    else
      echo "󰌢  $(${pkgs.nettools}/bin/hostname 2>/dev/null || ${pkgs.coreutils}/bin/cat /etc/hostname 2>/dev/null || ${pkgs.coreutils}/bin/uname -n)  •  x86_64"
    fi
  '';

  # Top-Center: Planner Agenda Pill (<0.5ms tmpfs read, updated by junix-plan-daemon)
  topAgendaScript = pkgs.writeShellScript "hyprlock-agenda" ''
    CACHE_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(${pkgs.coreutils}/bin/id -u)}"
    STATUS_FILE="$CACHE_DIR/junix-plan-lock.txt"
    if [ -s "$STATUS_FILE" ]; then
      ${pkgs.coreutils}/bin/head -n 1 "$STATUS_FILE"
    else
      echo "󰄬  Clear schedule"
    fi
  '';

  # Instant Caps Lock status
  capsLockScript = pkgs.writeShellScript "hyprlock-capslock" ''
    if ${pkgs.gnugrep}/bin/grep -q 1 /sys/class/leds/*capslock*/brightness 2>/dev/null; then
      echo "󰌾  CAPS LOCK ACTIVE"
    else
      echo ""
    fi
  '';
in
lib.mkIf hyprlandEnabled {
  programs.hyprlock = {
    enable = true;
    settings = {
      general = {
        hide_cursor = true;
        ignore_empty_input = true;
        immediate_render = false;
        text_trim = true;
      };

      background = [
        {
          monitor = "";
          path = "${inputs.wallpaper}/image/nix-flake-gruvbox.png";
          blur_passes = 3;
          blur_size = 7;
          noise = 0.015;
          contrast = 0.88;
          brightness = 0.75;
          vibrancy = 0.2;
        }
      ];

      # ==========================================
      # GLASS CONTAINERS (zindex = 0)
      # ==========================================
      shape = [
        # Top-Left: System Spec Pill (272px wide, headroom past the kernel text)
        {
          monitor = "";
          size = "272, 44";
          color = rgba p.bg_dim "0.82";
          rounding = 12;
          border_size = 1;
          border_color = rgba p.fg0 "0.28";
          shadow_passes = 0;
          zindex = 0;

          position = "40, -40";
          halign = "left";
          valign = "top";
        }

        # Top-Right: Power / Host Pill (240px wide, headroom past the hostname)
        {
          monitor = "";
          size = "240, 44";
          color = rgba p.bg_dim "0.82";
          rounding = 12;
          border_size = 1;
          border_color = rgba p.fg0 "0.28";
          shadow_passes = 0;
          zindex = 0;

          position = "-40, -40";
          halign = "right";
          valign = "top";
        }
      ]
      ++ lib.optional plannerEnabled {
        # Top-Center: Day Engine Agenda Pill (fits between Top-Left 272px and Top-Right 240px on 1280px+)
        monitor = "";
        size = "620, 44";
        color = rgba p.bg_dim "0.82";
        rounding = 12;
        border_size = 1;
        border_color = rgba p.accent "0.45";
        shadow_passes = 0;
        zindex = 0;

        position = "0, -40";
        halign = "center";
        valign = "top";
      }
      ++ [
        # Bottom-Left: Media Hub (420px width)
        {
          monitor = "";
          size = "420, 136";
          color = rgba p.bg_dim "0.82";
          rounding = 18;
          border_size = 2;
          border_color = rgba p.accent "0.75";
          shadow_passes = 0;
          zindex = 0;

          position = "40, 40";
          halign = "left";
          valign = "bottom";
        }

        # Bottom-Right: System Telemetry Hub (300px width)
        {
          monitor = "";
          size = "300, 136";
          color = rgba p.bg_dim "0.82";
          rounding = 18;
          border_size = 2;
          border_color = rgba p.accent "0.75";
          shadow_passes = 0;
          zindex = 0;

          position = "-40, 40";
          halign = "right";
          valign = "bottom";
        }
      ];

      # ==========================================
      # ALBUM ART (zindex = 1)
      # ==========================================
      image = [
        {
          monitor = "";
          path = "${blankPng}";
          size = 112;
          rounding = 12;
          border_size = 0;
          reload_time = 2;
          reload_cmd = "${fetchCover}";
          zindex = 1;

          position = "52, 52";
          halign = "left";
          valign = "bottom";
        }
      ];

      # ==========================================
      # LABELS (zindex = 1)
      # ==========================================
      label = [
        # --- TOP-LEFT CARD ---
        {
          monitor = "";
          text = "cmd[update:18000000] ${topLeftScript}";
          text_align = "left";
          color = rgb p.fg0;
          font_size = 12;
          font_family = "Fira Code Nerd Font Bold";
          shadow_passes = 0;
          zindex = 1;

          position = "54, -53";
          halign = "left";
          valign = "top";
        }

        # --- TOP-RIGHT CARD ---
        {
          monitor = "";
          text = "cmd[update:10000] ${topRightScript}";
          text_align = "right";
          color = rgb p.fg0;
          font_size = 12;
          font_family = "Fira Code Nerd Font Bold";
          shadow_passes = 0;
          zindex = 1;

          position = "-54, -53";
          halign = "right";
          valign = "top";
        }
      ]
      ++ lib.optional plannerEnabled {
        # --- TOP-CENTER AGENDA CARD ---
        monitor = "";
        text = "cmd[update:15000] ${topAgendaScript}";
        text_align = "center";
        color = rgb p.fg0;
        font_size = 12;
        font_family = "Fira Code Nerd Font Bold";
        shadow_passes = 0;
        zindex = 1;

        position = "0, -53";
        halign = "center";
        valign = "top";
      }
      ++ [
        # --- CENTER HERO: CLOCK & DATE ---
        {
          monitor = "";
          text = "$TIME";
          text_align = "center";
          color = rgb p.fg1;
          font_size = 140;
          font_family = "Fira Code Nerd Font Bold";
          shadow_passes = 0;
          zindex = 1;

          position = "0, 24.5%";
          halign = "center";
          valign = "center";
        }
        {
          monitor = "";
          text = ''cmd[update:60000] echo "<b>$(date +'%A, %d. %B %Y')</b>"'';
          text_align = "center";
          color = rgb p.yellow;
          font_size = 23;
          font_family = "Fira Code Nerd Font";
          shadow_passes = 0;
          zindex = 1;

          position = "0, 14%";
          halign = "center";
          valign = "center";
        }

        # --- CENTER: CAPS LOCK ALERT ---
        {
          monitor = "";
          text = "cmd[update:250] ${capsLockScript}";
          text_align = "center";
          color = rgb p.red;
          font_size = 13;
          font_family = "Fira Code Nerd Font Bold";
          shadow_passes = 0;
          zindex = 1;

          position = "0, 3.5%";
          halign = "center";
          valign = "center";
        }

        # --- CENTER AUTH: USER ICON & NAME ---
        {
          monitor = "";
          text = "󰌾   $USER";
          text_align = "center";
          color = rgb p.fg1;
          font_size = 24;
          font_family = "Fira Code Nerd Font Bold";
          shadow_passes = 0;
          zindex = 1;

          position = "0, -3.5%";
          halign = "center";
          valign = "center";
        }

        # --- BOTTOM-LEFT: MEDIA PLAYER LABELS ---
        # Fallback music icon behind cover
        {
          monitor = "";
          text = "󰎈";
          color = rgba p.accent "0.4";
          font_size = 46;
          font_family = "Fira Code Nerd Font";
          shadow_passes = 0;
          zindex = 1;

          position = "86, 88";
          halign = "left";
          valign = "bottom";
        }
        # Title
        {
          monitor = "";
          text = "cmd[update:1000] ${musicTitle}";
          text_align = "left";
          color = rgb p.fg1;
          font_size = 14;
          font_family = "Fira Code Nerd Font Bold";
          shadow_passes = 0;
          zindex = 1;

          position = "176, 138";
          halign = "left";
          valign = "bottom";
        }
        # Artist — Album
        {
          monitor = "";
          text = "cmd[update:1000] ${musicSub}";
          text_align = "left";
          color = rgb p.fg0;
          font_size = 12;
          font_family = "Fira Code Nerd Font";
          shadow_passes = 0;
          zindex = 1;

          position = "176, 114";
          halign = "left";
          valign = "bottom";
        }
        # Progress Bar & Time
        {
          monitor = "";
          text = "cmd[update:1000] ${musicStatus}";
          text_align = "left";
          color = rgb p.yellow;
          font_size = 11;
          font_family = "Fira Code Nerd Font";
          shadow_passes = 0;
          zindex = 1;

          position = "176, 90";
          halign = "left";
          valign = "bottom";
        }
        # Player & Volume
        {
          monitor = "";
          text = "cmd[update:1000] ${musicExtra}";
          text_align = "left";
          color = rgb p.grey2;
          font_size = 11;
          font_family = "Fira Code Nerd Font";
          shadow_passes = 0;
          zindex = 1;

          position = "176, 66";
          halign = "left";
          valign = "bottom";
        }

        # --- BOTTOM-RIGHT: SYSTEM TELEMETRY LABELS (RIGHT-ALIGNED) ---
        # CPU Temp & Load
        {
          monitor = "";
          text = "cmd[update:2000] ${cpuScript}";
          text_align = "right";
          color = rgb p.fg1;
          font_size = 12;
          font_family = "Fira Code Nerd Font Bold";
          shadow_passes = 0;
          zindex = 1;

          position = "-64, 138";
          halign = "right";
          valign = "bottom";
        }
        # Memory (GiB & %)
        {
          monitor = "";
          text = "cmd[update:2000] ${memScript}";
          text_align = "right";
          color = rgb p.yellow;
          font_size = 11;
          font_family = "Fira Code Nerd Font";
          shadow_passes = 0;
          zindex = 1;

          position = "-64, 114";
          halign = "right";
          valign = "bottom";
        }
        # Disk Space (Root /)
        {
          monitor = "";
          text = "cmd[update:5000] ${diskScript}";
          text_align = "right";
          color = rgb p.fg0;
          font_size = 11;
          font_family = "Fira Code Nerd Font";
          shadow_passes = 0;
          zindex = 1;

          position = "-64, 90";
          halign = "right";
          valign = "bottom";
        }
        # NixOS Gen & System Uptime
        {
          monitor = "";
          text = "cmd[update:5000] ${nixUptimeScript}";
          text_align = "right";
          color = rgb p.grey2;
          font_size = 11;
          font_family = "Fira Code Nerd Font";
          shadow_passes = 0;
          zindex = 1;

          position = "-64, 66";
          halign = "right";
          valign = "bottom";
        }
      ];

      # ==========================================
      # PASSWORD INPUT PILL (zindex = 2)
      # ==========================================
      input-field = [
        {
          monitor = "";
          size = "420, 60";
          outline_thickness = 2;
          rounding = 30;

          dots_size = 0.24;
          dots_spacing = 0.25;
          dots_center = true;
          dots_rounding = -1;

          outer_color = rgb p.accent; # solid accent rim
          inner_color = rgba p.bg_dim "0.9";
          font_color = rgb p.fg1;
          fade_on_empty = false;

          check_color = rgb p.green;
          fail_color = rgb p.red;
          fail_text = "<i>Incorrect ($ATTEMPTS)</i>";

          placeholder_text = ''<i><span foreground="##${hex p.grey2}">Password...</span></i>'';
          shadow_passes = 0;
          zindex = 2;

          position = "0, -11.5%";
          halign = "center";
          valign = "center";
        }
      ];
    };
  };

  # Keep the cropped cover art prepared while unlocked: playerctl
  # --follow reports the art URL on every track change, and fetchCover
  # then does the download and crop in the background, so the lock
  # screen never waits on the network for it.
  systemd.user.services.hyprlock-cover-warm = {
    Unit = {
      Description = "Prepare the hyprlock cover art on track changes";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = pkgs.writeShellScript "hyprlock-cover-warm" ''
        while true; do
          ${pkgs.playerctl}/bin/playerctl --follow metadata mpris:artUrl 2>/dev/null | while IFS= read -r _; do
            ${fetchCover} >/dev/null 2>&1 || true
          done
          ${pkgs.coreutils}/bin/sleep 2
        done
      '';
      Restart = "on-failure";
      RestartSec = 5;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };
}
