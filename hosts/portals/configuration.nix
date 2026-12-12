{ pkgs, ... }:

{
  imports = [
    ./hardware-configuration.nix
    ../../modules
  ];

  networking.hostName = "portals";
  system.stateVersion = "27.05";

  environment.systemPackages = with pkgs; [
    jellyfin-desktop
    tree
    kitty
  ];

  services.fstrim.enable = true;
  services.btrfs.autoScrub.enable = true;

  # --------------------custom options---------------

  custom = {
    system = {
      kernel = "latest";
      boot.silent.enable = true;
      security.hardening = {
        enable = true;
        # Every group falls back to the global domain on this board, and both
        # 6.18 and 7.3 allocate v2 AMD-Vi tables for the RX 6600's RID, faulting
        # PSP init (IO_PAGE_FAULT -> psp hw_init -22; see upstream 10bcc637f7a6).
        # Trusted devices use identity domains here; untrusted ones stay translated.
        iommu.defaultDomain = "passthrough";
      };
      ssh.enable = true;
      dns.mdns.enable = true;

      autoUpgrade = {
        enable = true;
        operation = "boot";
        allowReboot = false;
      };

      remoteBuilder = {
        enable = true;
        offload = true;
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
      amdgpu.enable = true;
      xbox-controller = {
        enable = true;
        disableLed = true;
      };
    };

    desktop = {
      plasma = {
        enable = true;
        excludePackages = with pkgs.kdePackages; [
          konsole
          elisa
          krdp
        ];
      };

      sound.enable = true;
      browsers.enable = true;
      messaging.enable = true;
      media.enable = true;
      office.enable = true;
      tools.enable = true;
      gaming.enable = true;
    };

    services = {
      printing.enable = true;
      playerctl.enable = true;
    };
  };

  # --------------------custom options end-----------
}
