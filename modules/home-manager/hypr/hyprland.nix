{
  config,
  osConfig ? null,
  lib,
  pkgs,
  ...
}:

let
  p = config.custom.theme.palette;
  inherit (import ../../theme/lib.nix { inherit lib; }) hex;
  hyprlandEnabled =
    if osConfig != null then (osConfig.custom.desktop.hyprland.enable or false) else true;
  hasNixosHyprland = osConfig != null && (osConfig.programs.hyprland.enable or false);
  # The autostarted apps below belong to optional feature modules: launch
  # them only when the host enables those features (they install the apps).
  messagingEnabled =
    if osConfig != null then (osConfig.custom.desktop.messaging.enable or false) else true;
  soundEnabled = if osConfig != null then (osConfig.custom.desktop.sound.enable or false) else true;
  plannerEnabled =
    if osConfig != null then
      (osConfig.custom.desktop.planner.enable or false)
    else
      (config.custom.desktop.planner.enable or true);
  duxCalendarEnabled =
    plannerEnabled
    && (
      if osConfig != null then
        (osConfig.custom.desktop.planner.duxCalendar.enable or true)
      else
        (config.custom.desktop.planner.duxCalendar.enable or true)
    );
  scripts = pkgs.custom or (import ../../../pkgs/scripts { inherit lib pkgs; });
  rofiThemes = import ../../../lib/rofi-themes.nix {
    inherit pkgs;
    palette = p;
  };
  # Frosted desktop layers, opt-in per host (the laptop skips the cost)
  layerBlur =
    if osConfig != null then (osConfig.custom.desktop.hyprland.layerBlur or false) else false;
  # Qt theme from qt.nix for everything launched from Hyprland: Home Manager
  # exports these only to shells and systemd services, and greetd starts
  # Hyprland outside both.
  qtEnv =
    lib.optionalString (config.home.sessionVariables ? QT_QPA_PLATFORMTHEME) ''
      hl.env("QT_QPA_PLATFORMTHEME", "${config.home.sessionVariables.QT_QPA_PLATFORMTHEME}")
    ''
    + lib.optionalString (config.home.sessionSearchVariables ? QT_PLUGIN_PATH) ''
      hl.env("QT_PLUGIN_PATH", "${lib.concatStringsSep ":" config.home.sessionSearchVariables.QT_PLUGIN_PATH}")
    '';

  # Apps & UI
  kitty = "${pkgs.kitty}/bin/kitty";
  rofi = "${pkgs.rofi}/bin/rofi";
  signal = "${pkgs.signal-desktop}/bin/signal-desktop";
  easyeffects = "${pkgs.easyeffects}/bin/easyeffects";
  fileManagerEnabled =
    if osConfig != null then
      (osConfig.custom.desktop.fileManager.enable or false)
    else
      (config.custom.desktop.fileManager.enable or false);
  fileManagerPkg =
    if osConfig != null then
      (osConfig.custom.desktop.fileManager.package or config.custom.desktop.fileManager.package)
    else
      (config.custom.desktop.fileManager.package or pkgs.nemo-with-extensions);
  fileManagerCmd = lib.getExe' fileManagerPkg "nemo";

  # CLI Utilities
  brightnessctl = "${pkgs.brightnessctl}/bin/brightnessctl";
  swayosdClient = "${config.services.swayosd.package}/bin/swayosd-client";
  makoctl = "${pkgs.mako}/bin/makoctl";
  cliphist = "${pkgs.cliphist}/bin/cliphist";
  wlPaste = "${pkgs.wl-clipboard}/bin/wl-paste";
  wlCopy = "${pkgs.wl-clipboard}/bin/wl-copy";
  notifySend = "${pkgs.libnotify}/bin/notify-send";
  hyprshot = "${pkgs.hyprshot}/bin/hyprshot";
  planBin = "${scripts.plan}/bin/plan";
  dcalBin =
    if (config.custom.desktop.planner.duxCalendar.package or null) != null then
      lib.getExe config.custom.desktop.planner.duxCalendar.package
    else
      "dcal";
  timePulseCmd =
    if plannerEnabled then
      ''"${planBin} pulse"''
    else
      ''[[${notifySend} -t 3000 "$(date +%H):$(date +%M) Uhr" "$(date)"]]'';

  # Power menu (shellchecked at build time by writeShellApplication)
  powerMenu = lib.getExe (
    pkgs.writeShellApplication {
      name = "hypr-power-menu";
      runtimeInputs = with pkgs; [
        rofi
        systemd
        hyprshutdown
      ];
      runtimeEnv.LIST_THEME = "${rofiThemes.list}";
      text = builtins.readFile ./scripts/power-menu.sh;
    }
  );

  # Window switcher (shellchecked at build time by writeShellApplication)
  windowSwitcher = lib.getExe (
    pkgs.writeShellApplication {
      name = "hypr-window-switcher";
      runtimeInputs = with pkgs; [
        rofi
        jq
        hyprland
      ];
      runtimeEnv.LIST_THEME = "${rofiThemes.list}";
      text = builtins.readFile ./scripts/window-switcher.sh;
    }
  );

  monitorConfig = import ../../../lib/hyprland-monitors.nix { inherit lib; } {
    monitors = if osConfig != null then (osConfig.custom.desktop.hyprland.monitors or [ ]) else [ ];
    inherit notifySend;
  };
in
lib.mkIf hyprlandEnabled {
  # Polkit agent as a user service bound to the Hyprland session. (The package
  # ships its binary in libexec/, so the old bin/ exec path never started.)
  services.hyprpolkitagent.enable = true;

  # On-screen display for volume, brightness and media keys: with no status
  # bar, this is the only visual feedback for them. Flat GTK CSS with the
  # selectors of swayosd's own stylesheet, recolored from the palette.
  services.swayosd = {
    enable = true;
    stylePath = pkgs.writeText "swayosd.css" (
      ''
        @define-color swayosd_bg3 ${p.bg3};
        @define-color swayosd_bg1 ${p.bg1};
        @define-color swayosd_bg0 ${p.bg0};
        @define-color swayosd_fg0 ${p.fg0};
        @define-color swayosd_accent ${p.accent};

      ''
      + builtins.readFile ./swayosd.css
    );
  };

  wayland.windowManager.hyprland = {
    enable = true;
    configType = "lua";
    portalPackage = lib.mkIf hasNixosHyprland null;
    systemd.enable = true;
    systemd.variables = [ "--all" ];
    extraConfig = ''
      local ctx = {
        wl_paste = "${wlPaste}",
        wl_copy = "${wlCopy}",
        cliphist = "${cliphist}",
        brightnessctl = "${brightnessctl}",
        signal = "${signal}",
        easyeffects = "${easyeffects}",
        swayosd_client = "${swayosdClient}",
        makoctl = "${makoctl}",
        kitty = "${kitty}",
        rofi = "${rofi}",
        rofi_list_theme = "${rofiThemes.list}",
        ${lib.optionalString fileManagerEnabled ''
          file_manager_cmd = "${fileManagerCmd}",
        ''}
        ${lib.optionalString plannerEnabled ''
          plan_rofi_cmd = "${planBin} rofi",
          plan_capture_cmd = "${planBin} rofi --capture",
        ''}${lib.optionalString duxCalendarEnabled ''
          dcal_toggle_cmd = "${dcalBin} toggle",
        ''}
        power_menu = "${powerMenu}",
        window_switcher = "${windowSwitcher}",
        hyprshot_cmd = "${hyprshot} -m region --freeze -o ${
          builtins.replaceStrings [ "\\" "\"" ] [ "\\\\" "\\\"" ] (
            lib.escapeShellArg config.programs.hyprshot.saveLocation
          )
        }",
        time_pulse_cmd = ${timePulseCmd},
        color_accent = "${hex p.accent}",
        color_orange = "${hex p.orange}",
        color_bg3 = "${hex p.bg3}",
        color_bg_dim = "${hex p.bg_dim}",
        messaging_enabled = ${lib.boolToString messagingEnabled},
        sound_enabled = ${lib.boolToString soundEnabled},
        layer_blur = ${lib.boolToString layerBlur},
        apply_qt_env = function()
          ${qtEnv}
        end,
        apply_monitors = function()
          ${monitorConfig.layout}
        end,
        apply_hdr_toggle = function(mainMod)
          ${monitorConfig.hdrToggle}
        end,
      }

    ''
    + builtins.readFile ./hyprland.lua;
  };
}
