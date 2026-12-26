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

  mkHyprlockScript =
    name: path: deps: extraEnv:
    pkgs.writeShellScript name ''
      export PATH=${lib.escapeShellArg (lib.makeBinPath deps)}:"$PATH"
      ${extraEnv}
      ${builtins.readFile path}
    '';

  # Cover art, normalized to a square. The image widget scales art to
  # fill its square box, so wide art (video thumbnails) overflows the
  # media hub; center-crop to a square once per track instead.
  fetchCover =
    mkHyprlockScript "hyprlock-cover" ./scripts/hyprlock-cover.sh
      (with pkgs; [
        coreutils
        curl
        imagemagick
        playerctl
        python3
      ])
      ''
        BLANK_PNG=${lib.escapeShellArg "${blankPng}"}
      '';

  # Song Title
  musicTitle = mkHyprlockScript "hyprlock-title" ./scripts/hyprlock-title.sh (with pkgs; [
    gnused
    playerctl
  ]) "";

  # Artist & Album
  musicSub = mkHyprlockScript "hyprlock-sub" ./scripts/hyprlock-sub.sh (with pkgs; [
    gnused
    playerctl
  ]) "";

  # Progress Bar & Time
  musicStatus = mkHyprlockScript "hyprlock-status" ./scripts/hyprlock-status.sh (with pkgs; [
    coreutils
    playerctl
  ]) "";

  # Player & Audio Output Volume
  musicExtra = mkHyprlockScript "hyprlock-musicextra" ./scripts/hyprlock-musicextra.sh (with pkgs; [
    pamixer
    playerctl
  ]) "";

  # CPU Temp & Load (<0.1ms via /sys & /proc)
  cpuScript = mkHyprlockScript "hyprlock-cpu" ./scripts/hyprlock-cpu.sh (with pkgs; [
    coreutils
    gawk
  ]) "";

  # Instant Memory (GiB & %)
  memScript = mkHyprlockScript "hyprlock-mem" ./scripts/hyprlock-mem.sh (with pkgs; [
    gawk
    procps
  ]) "";

  # Root Disk Usage
  diskScript = mkHyprlockScript "hyprlock-disk" ./scripts/hyprlock-disk.sh (with pkgs; [
    coreutils
    gawk
  ]) "";

  # NixOS Gen & Uptime
  nixUptimeScript = mkHyprlockScript "hyprlock-nixuptime" ./scripts/hyprlock-nixuptime.sh (
    with pkgs; [
      coreutils
      gawk
      gnugrep
    ]) "";

  # Top-Left: Distro & Kernel
  topLeftScript = mkHyprlockScript "hyprlock-topleft" ./scripts/hyprlock-topleft.sh (with pkgs; [
    coreutils
  ]) "";

  # Top-Right: Battery (if Laptop) or Hostname & Arch
  topRightScript = mkHyprlockScript "hyprlock-topright" ./scripts/hyprlock-topright.sh (with pkgs; [
    coreutils
    nettools
  ]) "";

  # Top-Center: Planner Agenda Pill (<0.5ms tmpfs read, updated by junix-plan-daemon)
  topAgendaScript = mkHyprlockScript "hyprlock-agenda" ./scripts/hyprlock-agenda.sh (with pkgs; [
    coreutils
  ]) "";

  # Instant Caps Lock status
  capsLockScript = mkHyprlockScript "hyprlock-capslock" ./scripts/hyprlock-capslock.sh (with pkgs; [
    gnugrep
  ]) "";
in
lib.mkIf hyprlandEnabled {
  programs.hyprlock = {
    enable = true;
    settings = {
      general = {
        hide_cursor = true;
        ignore_empty_input = true;
        immediate_render = false;
        disable_loading_bar = true;
        text_trim = true;
      };

      # Only global fadeIn/fadeOut and input-field animations exist in hyprlock;
      # paired with immediate_render = false this fades the screen in once ready.
      # Home Manager's default importantPrefixes emits `bezier` before `animation`.
      animations = {
        enabled = true;
        bezier = [
          "linear, 1, 1, 0, 0"
          "snappy, 0.16, 1.0, 0.3, 1.0"
        ];
        animation = [
          "fadeIn, 1, 3, snappy"
          "fadeOut, 1, 2, linear"
          "inputFieldDots, 1, 2, linear"
        ];
      };

      background = [
        {
          monitor = "";
          color = rgb p.bg_dim;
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
      ExecStart =
        mkHyprlockScript "hyprlock-cover-warm" ./scripts/hyprlock-cover-warm.sh
          (with pkgs; [
            coreutils
            playerctl
          ])
          ''
            FETCH_COVER=${lib.escapeShellArg "${fetchCover}"}
          '';
      Restart = "on-failure";
      RestartSec = 5;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };
}
