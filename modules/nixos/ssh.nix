{
  config,
  lib,
  ...
}:
let
  cfg = config.custom.system.ssh;
in
{
  options.custom.system.ssh = {
    enable = lib.mkEnableOption "OpenSSH server with key-only administration for root and the primary user";

    authorizedKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGmS2msoj3OiB3TKZ//iANhCnjXItQDC2VpXSzhcuraW"
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBp7q+GwPQeRaejko5ZdzwrpK/VsOhQsVpBTdZSLAuxz"
      ];
      description = ''
        SSH public keys authorized for root and the primary user. Also serves as
        the default for container authorization.
      '';
    };

    permitRootLogin = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Allow key-only root SSH login (prohibit-password), as used by
        `nh os switch --target-host root@<host>` and `nixos-rebuild --target-host`.
      '';
    };

    publishMdns = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Advertise <hostname>.local on the LAN via Avahi (IPv4 only).";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.authorizedKeys != [ ];
        message = "custom.system.ssh.authorizedKeys must not be empty when custom.system.ssh is enabled.";
      }
    ];

    services.openssh = {
      enable = true;
      openFirewall = true;
      startWhenNeeded = false;
      settings = {
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        PermitRootLogin = if cfg.permitRootLogin then "prohibit-password" else "no";
      };
    };

    users.users = {
      root.openssh.authorizedKeys.keys = cfg.authorizedKeys;
      ${config.custom.user}.openssh.authorizedKeys.keys = cfg.authorizedKeys;
    };

    services.avahi = lib.mkIf cfg.publishMdns {
      enable = true;
      openFirewall = true;
      settings = {
        server.use-ipv6 = false;
        publish = {
          disable-publishing = false;
          publish-addresses = true;
          publish-workstation = true;
        };
      };
    };
  };
}
