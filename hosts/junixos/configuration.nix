{
  config,
  pkgs,
  ...
}:

{
  imports = [
    ./hardware-configuration.nix
    ../../modules
  ];

  # Host identification
  networking.hostName = "junixos";
  system.stateVersion = "24.05";

  # Host-specific system packages
  environment.systemPackages = with pkgs; [
    bdcc
    ffmpeg
    gimp
    gparted
    lrcget
    tree
  ];

  # Host-specific daemons
  services.fstrim.enable = true;
  # Monthly checksum scrub of the btrfs root, to catch silent corruption early
  services.btrfs.autoScrub.enable = true;
  services.openssh = {
    enable = true;
    openFirewall = true;
  };

  sops.secrets.hotspot_password = {
    sopsFile = ../../secrets/junixos.yaml;
  };

  # --------------------custom options---------------

  custom = {
    system = {
      kernel = "cachyos";
      boot = {
        silent.enable = true;
        secureboot.enable = true;
      };
      android.enable = true;
      security.hardening.enable = true;
      dns.dnscrypt.enable = true;
      # Use junixsrv as a substituter without submitting local builds to it.
      # Local outputs are not automatically added to the server's cache.
      remoteBuilder = {
        enable = true;
        offload = false;
        extraHostAliases = [
          "junixsrv.internal"
          "music.junixsrv.internal"
          "tasks.junixsrv.internal"
          "cal.junixsrv.internal"
          "matrix.junixsrv.internal"
        ];
      };
    };

    hardware = {
      amdgpu = {
        enable = true;
        lact.enable = true;
      };
      xbox-controller = {
        enable = true;
        disableLed = true;
      };
    };

    desktop = {
      hyprland = {
        enable = true;
        # Frosted layers on the desktop; the laptop keeps the flat look
        layerBlur = true;
        monitors = [
          {
            output = "DP-2";
            mode = "2560x1440@100";
            position = "0x0";
            scale = 1;
          }
          {
            output = "DP-1";
            mode = "2560x1440@180";
            position = "2560x0";
            scale = 1;
            bitdepth = 10;
            cm = "srgb";
            hdr = true;
          }
        ];
      };
      greetd.enable = true;
      sound.enable = true;
      obs.enable = true;
      gaming = {
        enable = true;
        isolated.enable = true;
      };
      vscode.enable = true;
      tools.enable = true;
      fileManager.enable = true;
      browsers.enable = true;
      messaging.enable = true;
      media.enable = true;
      missnix.enable = true;
      planner.enable = true;
      flexing.enable = true;
      office.enable = true;
    };

    services = {
      ai.enable = true;
      hotspot = {
        enable = true;
        wifiInterface = "wlp0s20f0u3";
        ethernetInterface = "enp7s0";
        ssid = "6+7";
        passwordFile = config.sops.secrets.hotspot_password.path;
      };
      syncthing.enable = true;
      # Serves movies; music moved to Navidrome on junixsrv.
      jellyfin.enable = true;
      immich.enable = true;
      meilisearch.enable = true;
      archisteamfarm.enable = true;
      openrgb.enable = true;
      zapret.enable = true;
      printing.enable = true;
      playerctl.enable = true;
      backup = {
        enable = true;
        deviceUuid = "1756e51a-bb5f-4480-9c81-69dda3d3318b";
      };
    };
  };

  # --------------------custom options end-----------
}
