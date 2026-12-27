{
  inputs,
  nixpkgs,
  pkgs,
  self,
}:
let
  inherit (nixpkgs) lib;
  system = pkgs.stdenv.hostPlatform.system;

  evalFileManager =
    extraConfig:
    (lib.nixosSystem {
      inherit system;
      modules = [
        ../modules/nixos/file-manager.nix
        {
          networking.hostName = "file-manager-test";
          system.stateVersion = "27.05";
        }
        extraConfig
      ];
    }).config;

  disabled = evalFileManager { };

  enabled = evalFileManager {
    custom.desktop.fileManager.enable = true;
  };

  noThumbnails = evalFileManager {
    custom.desktop.fileManager = {
      enable = true;
      thumbnails.enable = false;
    };
  };

  noDefault = evalFileManager {
    custom.desktop.fileManager = {
      enable = true;
      setDefault = false;
    };
  };

  containerEnabled = evalFileManager {
    boot.isContainer = true;
    custom.desktop.fileManager.enable = true;
  };

  hasNamed = name: lib.any (p: (p.name or "") == name);
  hasPname = pname: lib.any (p: (p.pname or "") == pname);
  expectedArchivePkgs =
    if pkgs ? nemo-fileroller then [ pkgs.file-roller ] else lib.optional (pkgs ? unfold) pkgs.unfold;
  standaloneArchivePkgs =
    if standalonePkgs ? nemo-fileroller then
      [ standalonePkgs.file-roller ]
    else
      lib.optional (standalonePkgs ? unfold) standalonePkgs.unfold;

  dbusServicePkg = lib.findFirst (
    p: (p.name or "") == "org.freedesktop.FileManager1.service"
  ) null enabled.services.dbus.packages;
  pdfThumbPkg = lib.findFirst (
    p: (p.name or "") == "pdf.thumbnailer"
  ) null enabled.environment.systemPackages;

  desktopHost = self.nixosConfigurations.junixos.config;
  laptopHost = self.nixosConfigurations.junixbook.config;
  portalsHost = self.nixosConfigurations.portals.config;
  serverHost = self.nixosConfigurations.junixsrv.config;

  desktopHome = desktopHost.home-manager.users.${desktopHost.custom.user};
  laptopHome = laptopHost.home-manager.users.${laptopHost.custom.user};
  portalsHome = portalsHost.home-manager.users.${portalsHost.custom.user};

  standalonePkgs = import inputs.nixpkgs {
    inherit system;
    config.allowUnfree = true;
  };

  standaloneDefault =
    (inputs.home-manager.lib.homeManagerConfiguration {
      pkgs = standalonePkgs;
      extraSpecialArgs = { inherit inputs; };
      modules = [
        ../modules/home-manager
        {
          home.username = "test";
          home.homeDirectory = "/home/test";
          home.stateVersion = "24.05";
        }
      ];
    }).config;

  standaloneEnabled =
    (inputs.home-manager.lib.homeManagerConfiguration {
      pkgs = standalonePkgs;
      extraSpecialArgs = { inherit inputs; };
      modules = [
        ../modules/home-manager
        {
          home.username = "test";
          home.homeDirectory = "/home/test";
          home.stateVersion = "24.05";
          custom.desktop.fileManager = {
            enable = true;
            terminal = "alacritty";
          };
        }
      ];
    }).config;

  stTerminal = standaloneEnabled.dconf.settings."org/cinnamon/desktop/applications/terminal";
  dkTerminal = desktopHome.dconf.settings."org/cinnamon/desktop/applications/terminal";
in
assert !disabled.custom.desktop.fileManager.enable;
assert !disabled.services.gvfs.enable;
assert !disabled.services.udisks2.enable;
assert !(hasPname "nemo-with-extensions" disabled.environment.systemPackages);
assert !(builtins.elem "/share/nemo" disabled.environment.pathsToLink);
assert !(disabled.xdg.mime.defaultApplications ? "inode/directory");
assert !(hasNamed "org.freedesktop.FileManager1.service" disabled.services.dbus.packages);

assert enabled.programs.dconf.enable;
assert enabled.services.gvfs.enable;
assert enabled.services.udisks2.enable;
assert builtins.elem enabled.custom.desktop.fileManager.package enabled.environment.systemPackages;
assert !(hasPname "folder-color-switcher" enabled.environment.systemPackages);
assert lib.all (p: builtins.elem p enabled.environment.systemPackages) expectedArchivePkgs;
assert builtins.elem pkgs.ffmpegthumbnailer enabled.environment.systemPackages;
assert builtins.elem pkgs.gnome-epub-thumbnailer enabled.environment.systemPackages;
assert builtins.elem pkgs.libgsf enabled.environment.systemPackages;
assert builtins.elem pkgs.libheif.bin enabled.environment.systemPackages;
assert builtins.elem pkgs.libheif.out enabled.environment.systemPackages;
assert dbusServicePkg != null;
assert pdfThumbPkg != null;
assert builtins.elem "/share/thumbnailers" enabled.environment.pathsToLink;
assert builtins.elem "/share/nemo" enabled.environment.pathsToLink;
assert builtins.elem pkgs.librsvg enabled.programs.gdk-pixbuf.modulePackages;
assert builtins.elem pkgs.webp-pixbuf-loader enabled.programs.gdk-pixbuf.modulePackages;
assert enabled.xdg.mime.defaultApplications."inode/directory" == "nemo.desktop";
assert enabled.xdg.mime.defaultApplications."application/x-gnome-saved-search" == "nemo.desktop";

assert !(builtins.elem pkgs.ffmpegthumbnailer noThumbnails.environment.systemPackages);
assert !(hasNamed "pdf.thumbnailer" noThumbnails.environment.systemPackages);
assert builtins.elem "/share/nemo" noThumbnails.environment.pathsToLink;
assert !(builtins.elem pkgs.webp-pixbuf-loader noThumbnails.programs.gdk-pixbuf.modulePackages);

assert !(noDefault.xdg.mime.defaultApplications ? "inode/directory");
assert !(hasNamed "org.freedesktop.FileManager1.service" noDefault.services.dbus.packages);

assert !containerEnabled.services.gvfs.enable;
assert !containerEnabled.services.udisks2.enable;

assert desktopHost.custom.desktop.fileManager.enable;
assert laptopHost.custom.desktop.fileManager.enable;
assert !portalsHost.custom.desktop.fileManager.enable;
assert !serverHost.custom.desktop.fileManager.enable;
assert desktopHost.services.gvfs.enable && desktopHost.services.udisks2.enable;
assert laptopHost.services.gvfs.enable && laptopHost.services.udisks2.enable;
assert !portalsHost.services.gvfs.enable && !serverHost.services.gvfs.enable;
assert desktopHost.xdg.mime.defaultApplications."inode/directory" == "nemo.desktop";
assert laptopHost.xdg.mime.defaultApplications."inode/directory" == "nemo.desktop";
assert !(portalsHost.xdg.mime.defaultApplications ? "inode/directory");
assert !desktopHome.xdg.mimeApps.enable;
assert dkTerminal.exec == "kitty";
assert dkTerminal.exec-arg == "-e";
assert desktopHome.dconf.settings."org/nemo/preferences".show-open-in-terminal-toolbar;
assert desktopHome.wayland.windowManager.hyprland.portalPackage == null;
assert laptopHome.wayland.windowManager.hyprland.portalPackage == null;
assert lib.hasInfix ''hl.bind(mainMod .. " + E", hl.dsp.exec_cmd(ctx.file_manager_cmd))''
  desktopHome.wayland.windowManager.hyprland.extraConfig;
assert !(lib.hasInfix "yazi_cmd" desktopHome.wayland.windowManager.hyprland.extraConfig);
assert !(lib.hasInfix "SHIFT + E" desktopHome.wayland.windowManager.hyprland.extraConfig);
assert lib.hasInfix "/bin/nemo" desktopHome.wayland.windowManager.hyprland.extraConfig;
assert lib.hasInfix ''hl.bind(mainMod .. " + E", hl.dsp.exec_cmd(ctx.file_manager_cmd))''
  laptopHome.wayland.windowManager.hyprland.extraConfig;
assert !(lib.hasInfix "yazi_cmd" laptopHome.wayland.windowManager.hyprland.extraConfig);
assert !(portalsHome.dconf.settings ? "org/cinnamon/desktop/applications/terminal");

assert !standaloneDefault.custom.desktop.fileManager.enable;
assert !(standaloneDefault.dconf.settings ? "org/cinnamon/desktop/applications/terminal");
assert
  !(lib.hasInfix "file_manager_cmd =" standaloneDefault.wayland.windowManager.hyprland.extraConfig);
assert !(lib.hasInfix "/bin/nemo" standaloneDefault.wayland.windowManager.hyprland.extraConfig);
assert !(lib.hasInfix "yazi_cmd" standaloneDefault.wayland.windowManager.hyprland.extraConfig);

assert standaloneEnabled.custom.desktop.fileManager.enable;
assert builtins.elem standaloneEnabled.custom.desktop.fileManager.package
  standaloneEnabled.home.packages;
assert lib.all (p: builtins.elem p standaloneEnabled.home.packages) standaloneArchivePkgs;
assert standaloneEnabled.xdg.mimeApps.enable;
assert standaloneEnabled.xdg.mimeApps.defaultApplications."inode/directory" == [ "nemo.desktop" ];
assert stTerminal.exec == "alacritty";
assert stTerminal.exec-arg == "-e";
assert lib.hasInfix ''hl.bind(mainMod .. " + E", hl.dsp.exec_cmd(ctx.file_manager_cmd))''
  standaloneEnabled.wayland.windowManager.hyprland.extraConfig;
assert standaloneEnabled.wayland.windowManager.hyprland.portalPackage != null;
assert lib.hasSuffix ".drv" standaloneEnabled.home.activationPackage.drvPath;

pkgs.runCommand "file-manager-options" { } ''
  dbus_file="${dbusServicePkg}/share/dbus-1/services/org.freedesktop.FileManager1.service"
  grep -Fx 'Name=org.freedesktop.FileManager1' "$dbus_file"
  grep -Eq '^Exec=.*/bin/nemo --no-default-window$' "$dbus_file"

  thumb_file="${pdfThumbPkg}/share/thumbnailers/pdf.thumbnailer"
  grep -Fx 'MimeType=application/pdf;application/x-pdf;' "$thumb_file"
  try_exec="$(sed -n 's/^TryExec=//p' "$thumb_file")"
  test -x "$try_exec"

  mkdir -p "$out"
''
