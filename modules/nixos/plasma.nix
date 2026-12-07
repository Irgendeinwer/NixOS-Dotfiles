{
  config,
  lib,
  ...
}:
let
  cfg = config.custom.desktop.plasma;
in
{
  options.custom.desktop.plasma = {
    enable = lib.mkEnableOption "KDE Plasma 6 (Wayland) desktop environment with SDDM";

    xkbLayout = lib.mkOption {
      type = lib.types.str;
      default = "de";
      description = "XKB keyboard layout for SDDM and the initial Plasma session.";
    };

    excludePackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      example = lib.literalExpression "with pkgs.kdePackages; [ konsole elisa krdp ]";
      description = "Optional Plasma 6 applications to exclude from the default desktop set.";
    };

    autoLogin = {
      enable = lib.mkEnableOption "SDDM automatic login (off by default: SDDM prompts for a password)";
      user = lib.mkOption {
        type = lib.types.str;
        default = config.custom.user;
        defaultText = lib.literalExpression "config.custom.user";
        description = "User to log in automatically when autoLogin is enabled.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !config.custom.desktop.greetd.enable;
        message = "custom.desktop.plasma uses SDDM; disable custom.desktop.greetd.enable on Plasma hosts.";
      }
    ];

    services.desktopManager.plasma6.enable = true;
    environment.plasma6.excludePackages = cfg.excludePackages;

    # SDDM's KWin greeter reads services.xserver.xkb even without Xorg.
    services.xserver.xkb.layout = lib.mkDefault cfg.xkbLayout;

    services.displayManager = {
      # Upstream plasma6.nix defaults defaultSession to "plasma".
      autoLogin = lib.mkIf cfg.autoLogin.enable {
        enable = true;
        user = cfg.autoLogin.user;
      };
      sddm = {
        enable = true;
        autoNumlock = lib.mkDefault true;
        wayland = {
          enable = true;
          compositor = "kwin";
        };
      };
    };

    # mkDefault avoids conflicting with hypr.nix when both sessions are installed.
    environment.sessionVariables.NIXOS_OZONE_WL = lib.mkDefault "1";

    xdg.portal.xdgOpenUsePortal = lib.mkDefault true;
  };
}
