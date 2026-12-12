{
  inputs,
  nixpkgs,
  pkgs,
  system,
  sopsModule,
}:
let
  inherit (nixpkgs) lib;

  hasPname = name: packages: lib.any (p: (p.pname or null) == name) packages;

  evalPlasmaSystem =
    extra:
    (lib.nixosSystem {
      inherit system;
      modules = [
        sopsModule
        ../modules/nixos/base.nix
        ../modules/nixos/desktop.nix
        ../modules/nixos/hypr.nix
        ../modules/nixos/greetd.nix
        ../modules/nixos/plasma.nix
        ../modules/nixos/sound.nix
        ../modules/nixos/theme.nix
        (
          { pkgs, ... }:
          {
            networking.hostName = "plasma-test";
            system.stateVersion = "27.05";
            custom.user = "test";
            custom.desktop.plasma = {
              enable = true;
              excludePackages = [ pkgs.kdePackages.konsole ];
            };
            custom.desktop.sound.enable = true;
          }
        )
        extra
      ];
    }).config;

  plasmaSystem = evalPlasmaSystem { };
  autoLoginSystem = evalPlasmaSystem { custom.desktop.plasma.autoLogin.enable = true; };
  greetdConflict = evalPlasmaSystem { custom.desktop.greetd.enable = true; };
  desktopOptOutSystem = evalPlasmaSystem { custom.desktop.enable = false; };
  dualSessionSystem = evalPlasmaSystem { custom.desktop.hyprland.enable = true; };

  standalonePkgs = import inputs.nixpkgs {
    inherit system;
    config.allowUnfree = true;
  };

  home =
    (inputs.home-manager.lib.homeManagerConfiguration {
      pkgs = standalonePkgs;
      extraSpecialArgs = {
        inherit inputs;
        osConfig = plasmaSystem;
      };
      modules = [
        ../modules/home-manager
        ../modules/profiles/plasma.nix
        {
          home.username = "test";
          home.homeDirectory = "/home/test";
          home.stateVersion = "27.05";
          programs.plasma = {
            workspace = {
              wallpaper = "${../assets/nightly-icon.png}";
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
            configFile."kcminputrc"."Keyboard"."NumLock" = 0;
          };
        }
      ];
    }).config;

  # Desktop baseline opted out: hyprcursor.nix and gtk.nix leave pointerCursor
  # and iconTheme undefined; modules/profiles/plasma.nix must not force either.
  optOutHome =
    (inputs.home-manager.lib.homeManagerConfiguration {
      pkgs = standalonePkgs;
      extraSpecialArgs = {
        inherit inputs;
        osConfig = desktopOptOutSystem;
      };
      modules = [
        ../modules/home-manager
        ../modules/profiles/plasma.nix
        {
          home.username = "test";
          home.homeDirectory = "/home/test";
          home.stateVersion = "27.05";
        }
      ];
    }).config;

  # Minimal standalone import without modules/home-manager at all.
  minimalHome =
    (inputs.home-manager.lib.homeManagerConfiguration {
      pkgs = standalonePkgs;
      extraSpecialArgs = { inherit inputs; };
      modules = [
        ../modules/profiles/plasma.nix
        {
          home.username = "test";
          home.homeDirectory = "/home/test";
          home.stateVersion = "27.05";
        }
      ];
    }).config;

  hasFailedAssertion =
    prefix: cfg: lib.any (a: !a.assertion && lib.hasPrefix prefix a.message) cfg.assertions;
in
assert plasmaSystem.custom.desktop.enable && plasmaSystem.custom.desktop.wayland.enable;
assert plasmaSystem.services.desktopManager.plasma6.enable;
assert plasmaSystem.services.displayManager.sddm.enable;
assert plasmaSystem.services.displayManager.sddm.wayland.enable;
assert plasmaSystem.services.displayManager.sddm.wayland.compositor == "kwin";
assert plasmaSystem.services.displayManager.defaultSession == "plasma";
assert !plasmaSystem.services.displayManager.autoLogin.enable;
assert !plasmaSystem.services.greetd.enable && !plasmaSystem.programs.hyprland.enable;
assert !plasmaSystem.services.xserver.enable;
assert plasmaSystem.services.xserver.xkb.layout == "de";
assert plasmaSystem.xdg.portal.enable && plasmaSystem.xdg.portal.xdgOpenUsePortal;
assert hasPname "xdg-desktop-portal-kde" plasmaSystem.xdg.portal.extraPortals;
assert
  plasmaSystem.environment.plasma6.excludePackages
  == plasmaSystem.custom.desktop.plasma.excludePackages;
assert map (p: p.pname) plasmaSystem.environment.plasma6.excludePackages == [ "konsole" ];
assert plasmaSystem.hardware.graphics.enable;
assert plasmaSystem.environment.sessionVariables.NIXOS_OZONE_WL == "1";
assert hasPname "wl-clipboard" plasmaSystem.environment.systemPackages;

assert !desktopOptOutSystem.custom.desktop.enable;
assert desktopOptOutSystem.services.desktopManager.plasma6.enable;
assert
  dualSessionSystem.programs.hyprland.enable
  && dualSessionSystem.services.desktopManager.plasma6.enable;
assert dualSessionSystem.environment.sessionVariables.NIXOS_OZONE_WL == "1";
assert dualSessionSystem.services.displayManager.defaultSession == "plasma";

assert autoLoginSystem.services.displayManager.autoLogin.enable;
assert autoLoginSystem.services.displayManager.autoLogin.user == "test";
assert autoLoginSystem.services.displayManager.sessionData.autologinSession == "plasma";
assert hasFailedAssertion "custom.desktop.plasma uses SDDM" greetdConflict;

assert home.programs.plasma.enable && !home.programs.plasma.overrideConfig;
assert !home.services.mako.enable && !home.qt.enable;
assert home.gtk.enable && !(home.gtk.gtk3.extraConfig ? gtk-decoration-layout);
assert home.programs.kitty.enable && home.programs.rofi.enable;
assert home.home.pointerCursor.enable && !home.home.pointerCursor.hyprcursor.enable;
assert !home.wayland.windowManager.hyprland.enable;
assert !(home.systemd.user.services ? mpvpaper) && !(home.systemd.user.services ? hyprpaper);
assert !(home.systemd.user.services ? junix-plan-daemon) && !(home.systemd.user.services ? dcal);
assert !home.programs.zen-browser.enable;
assert home.programs.plasma.workspace.iconTheme == "Gruvbox-Plus-Dark";
assert home.programs.plasma.workspace.cursor.theme == "BreezeX-RosePine-Linux";
assert home.programs.plasma.workspace.cursor.size == 32;
assert home.programs.plasma.powerdevil.AC.turnOffDisplay.idleTimeout == -1;
assert home.programs.plasma.powerdevil.AC.autoSuspend.action == 0;
assert home.xdg.configFile ? "autostart/easyeffects-service.desktop";
assert lib.hasInfix "--gapplication-service"
  home.xdg.configFile."autostart/easyeffects-service.desktop".text;
assert lib.hasInfix "OnlyShowIn=KDE;"
  home.xdg.configFile."autostart/easyeffects-service.desktop".text;

assert !optOutHome.home.pointerCursor.enable && optOutHome.gtk.iconTheme == null;
assert optOutHome.programs.plasma.enable;
assert optOutHome.programs.plasma.workspace.cursor == null;
assert optOutHome.programs.plasma.workspace.iconTheme == null;
assert minimalHome.programs.plasma.enable && !minimalHome.programs.plasma.overrideConfig;
assert minimalHome.programs.plasma.workspace.cursor == null;
assert minimalHome.programs.plasma.workspace.iconTheme == null;
assert minimalHome.programs.plasma.input.keyboard.numlockOnStartup == "on";

# Force the complete Home Manager activation derivations and their assertions.
assert lib.hasSuffix ".drv" home.home.activationPackage.drvPath;
assert lib.hasSuffix ".drv" optOutHome.home.activationPackage.drvPath;
assert lib.hasSuffix ".drv" minimalHome.home.activationPackage.drvPath;

pkgs.runCommand "plasma-option-combinations" { } ''
  mkdir -p "$out"
''
