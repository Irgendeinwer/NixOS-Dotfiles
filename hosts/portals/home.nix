{
  inputs,
  osConfig,
  ...
}:
let
  user = osConfig.custom.user;
in
{
  home.username = user;
  home.homeDirectory = "/home/${user}";

  imports = [
    ../../modules/home-manager
    ../../modules/profiles/plasma.nix
  ];

  # custom.desktop.browsers.enable defaults Zen on; leave Zen unmanaged on this host.
  programs.zen-browser.enable = false;

  programs.plasma = {
    workspace = {
      wallpaper = "${inputs.wallpaper}/image/wallhaven-yqe3r7.jpg";
      wallpaperFillMode = "preserveAspectCrop";
    };

    kscreenlocker = {
      autoLock = false;
      lockOnResume = false;
      lockOnStartup = false;
    };

    powerdevil.AC = {
      powerButtonAction = "showLogoutScreen";
      autoSuspend.action = "nothing";
      turnOffDisplay.idleTimeout = "never";
      dimDisplay.enable = false;
    };
  };

  home.stateVersion = "27.05";
}
