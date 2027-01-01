{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.custom.services.hotspot;
in
{
  options.custom.services.hotspot = {
    enable = lib.mkEnableOption "High-Speed 5GHz Hotspot";

    wifiInterface = lib.mkOption {
      type = lib.types.str;
      description = "The name of the USB Wi-Fi interface (e.g., wlp0s20f0u7).";
    };

    ethernetInterface = lib.mkOption {
      type = lib.types.str;
      description = "The name of the internet source interface (e.g., enp7s0).";
    };

    ssid = lib.mkOption {
      type = lib.types.str;
      default = "6-7";
    };

    password = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Plaintext password (fallback). Prefer passwordFile for declarative secrets.";
    };

    passwordFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Path to file containing hotspot password (e.g. from sops-nix).";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.password != null || cfg.passwordFile != null;
        message = "custom.services.hotspot needs either password or passwordFile, otherwise the access point is created without encryption.";
      }
    ];

    boot.kernelParams = [ "usbcore.autosuspend=-1" ];
    boot.extraModprobeConfig = ''
      options rtw88_core disable_aspm=y
      options rtw88_pci disable_aspm=y
      options 88x2bu rtw_power_mgnt=0 rtw_dynamic_ps=0
    '';
    boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
    hardware.wirelessRegulatoryDatabase = true;

    systemd.services.hotspot = {
      description = "High-Speed 5GHz Hotspot";

      conflicts = [
        "suspend.target"
        "hibernate.target"
      ];
      wantedBy = [ "sys-subsystem-net-devices-${cfg.wifiInterface}.device" ];
      bindsTo = [ "sys-subsystem-net-devices-${cfg.wifiInterface}.device" ];
      after = [
        "network.target"
        "NetworkManager.service"
        "sys-subsystem-net-devices-${cfg.wifiInterface}.device"
      ];

      serviceConfig = {
        Type = "simple";
        RuntimeDirectory = "hotspot";
        RuntimeDirectoryMode = "0700";
        ExecStartPre = "${lib.getExe pkgs.iw} reg set DE";
        ExecStart = lib.getExe (
          pkgs.writeShellApplication {
            name = "start-hotspot";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.linux-wifi-hotspot
            ];
            runtimeEnv = {
              SSID = cfg.ssid;
              WIFI_IFACE = cfg.wifiInterface;
              INTERNET_IFACE = cfg.ethernetInterface;
              PASSWORD_FILE = if cfg.passwordFile != null then cfg.passwordFile else "";
              PASSWORD = if cfg.passwordFile == null && cfg.password != null then cfg.password else "";
            };
            text = builtins.readFile ./scripts/start-hotspot.sh;
          }
        );
        ExecStop = "${lib.getExe' pkgs.linux-wifi-hotspot "create_ap"} --stop ${lib.escapeShellArg cfg.wifiInterface}";
        Restart = "on-failure";
        RestartSec = "5s";
      };
    };

    networking.networkmanager.unmanaged = [ "interface-name:${cfg.wifiInterface}" ];
    networking.firewall.trustedInterfaces = [ cfg.wifiInterface ];

    environment.systemPackages = [
      pkgs.linux-wifi-hotspot
      pkgs.iw
    ];
  };
}
