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
        ExecStartPre = "${pkgs.iw}/bin/iw reg set DE";
        ExecStart = pkgs.writeShellScript "start-hotspot" ''
          set -eu
          umask 077
          ${lib.optionalString (cfg.passwordFile != null) ''
            PASS="$(${pkgs.coreutils}/bin/cat ${lib.escapeShellArg cfg.passwordFile})"
          ''}
          ${lib.optionalString (cfg.passwordFile == null && cfg.password != null) ''
            PASS=${lib.escapeShellArg cfg.password}
          ''}
          SSID=${lib.escapeShellArg cfg.ssid}
          WIFI_IFACE=${lib.escapeShellArg cfg.wifiInterface}
          INTERNET_IFACE=${lib.escapeShellArg cfg.ethernetInterface}
          if [ -z "$PASS" ]; then
            echo "hotspot: error: passphrase must not be empty" >&2
            exit 1
          fi
          case "$PASS$SSID$WIFI_IFACE$INTERNET_IFACE" in
            *$'\n'*)
              echo "hotspot: error: SSID, passphrase, and interface names must not contain newlines" >&2
              exit 1
              ;;
          esac
          cfg_file="$(${pkgs.coreutils}/bin/mktemp "$RUNTIME_DIRECTORY/create_ap.XXXXXX")"
          trap '${pkgs.coreutils}/bin/rm -f "$cfg_file"' EXIT
          printf '%s\n' \
            'SHARE_METHOD=nat' \
            'IEEE80211N=1' \
            'IEEE80211AC=1' \
            'HT_CAPAB=[HT40+][SHORT-GI-20][SHORT-GI-40]' \
            'VHT_CAPAB=[MAX-A-MPDU-LEN-EXP-7][VHT80][SHORT-GI-80][RX-STBC1]' \
            'FREQ_BAND=5' \
            'CHANNEL=36' \
            "WIFI_IFACE=$WIFI_IFACE" \
            "INTERNET_IFACE=$INTERNET_IFACE" \
            "SSID=$SSID" \
            "PASSPHRASE=$PASS" > "$cfg_file"
          ${pkgs.linux-wifi-hotspot}/bin/create_ap --config "$cfg_file" &
          ap_pid=$!
          trap 'kill -TERM "$ap_pid" 2>/dev/null || true; wait "$ap_pid" 2>/dev/null || true' TERM INT
          wait "$ap_pid"
        '';
        ExecStop = "${pkgs.linux-wifi-hotspot}/bin/create_ap --stop ${lib.escapeShellArg cfg.wifiInterface}";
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
