# Explicitly imported by Plasma hosts (outside the Home Manager directory scan).
{
  config,
  inputs,
  lib,
  osConfig ? null,
  pkgs,
  ...
}:
let
  xkbLayout =
    if osConfig != null then (osConfig.custom.desktop.plasma.xkbLayout or "de") else "de";
  soundEnabled =
    if osConfig != null then (osConfig.custom.desktop.sound.enable or false) else true;
in
{
  imports = [ inputs.plasma-manager.homeModules.plasma-manager ];

  assertions = [
    {
      assertion = osConfig == null || (osConfig.custom.desktop.plasma.enable or false);
      message = "modules/plasma requires custom.desktop.plasma.enable = true in NixOS.";
    }
  ];

  # Integrated NixOS gates both via osConfig; also cover standalone imports.
  services.mako.enable = lib.mkForce false;
  qt.enable = lib.mkForce false;

  programs.plasma = {
    enable = lib.mkDefault true;
    # Keep manual System Settings changes outside plasma-manager.
    overrideConfig = lib.mkDefault false;

    workspace = {
      theme = lib.mkDefault "breeze-dark";
      colorScheme = lib.mkDefault "BreezeDark";
      widgetStyle = lib.mkDefault "breeze";
      iconTheme =
        lib.mkIf (config.gtk.iconTheme != null)
          (lib.mkDefault config.gtk.iconTheme.name);
      cursor = {
        theme = lib.mkDefault config.home.pointerCursor.name;
        size = lib.mkDefault config.home.pointerCursor.size;
      };
      splashScreen.theme = lib.mkDefault "None";
    };

    input.keyboard = {
      layouts = lib.mkDefault [ { layout = xkbLayout; } ];
      numlockOnStartup = lib.mkDefault "on";
    };
  };

  # Hyprland uses exec-once; Plasma starts background apps via XDG autostart.
  xdg.configFile."autostart/easyeffects-service.desktop" = lib.mkIf soundEnabled {
    text = ''
      [Desktop Entry]
      Type=Application
      Name=EasyEffects
      Comment=Audio effects for PipeWire applications
      Exec=${lib.getExe pkgs.easyeffects} --gapplication-service
      Terminal=false
      X-KDE-StartupNotify=false
    '';
  };
}
