{
  nixpkgs,
  sopsModule,
  system,
  pkgs,
}:
let
  inherit (nixpkgs) lib;
  adminKeys = import ../lib/admin-ssh-keys.nix;
  customKeys = [ "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGmS2msoj3OiB3TKZ//iANhCnjXItQDC2VpXSzhcuraW" ];

  evalSsh =
    {
      enable ? true,
      permitRootLogin ? true,
      publishMdns ? true,
      authorizedKeys ? adminKeys,
      extraModules ? [ ],
      extraConfig ? { },
    }:
    (lib.nixosSystem {
      inherit system;
      modules = [
        sopsModule
        {
          options.custom.user = lib.mkOption {
            type = lib.types.str;
            default = "test";
          };
        }
        ../modules/nixos/ssh.nix
        {
          networking.hostName = "ssh-test";
          system.stateVersion = "27.05";
          custom.system.ssh = {
            inherit
              enable
              permitRootLogin
              publishMdns
              authorizedKeys
              ;
          };
        }
      ]
      ++ extraModules
      ++ [ extraConfig ];
    }).config;

  defaults = evalSsh { };
  noRoot = evalSsh { permitRootLogin = false; };
  noMdns = evalSsh { publishMdns = false; };
  custom = evalSsh { authorizedKeys = customKeys; };
  emptyKeys = evalSsh { authorizedKeys = [ ]; };
  disabledEmpty = evalSsh {
    enable = false;
    authorizedKeys = [ ];
  };
  withBuilder = evalSsh {
    extraModules = [ ../modules/nixos/remote-builder.nix ];
    extraConfig = {
      services.resolved.enable = false;
      custom.system.remoteBuilder = {
        enable = true;
        offload = false;
      };
    };
  };

  withPrinting = evalSsh {
    extraModules = [ ../modules/services/printing.nix ];
    extraConfig.custom.services.printing.enable = true;
  };

  containerFollowsSsh = evalSsh {
    authorizedKeys = customKeys;
    extraModules = [ ../modules/nixos/container.nix ];
    extraConfig.custom.system.container.enable = false;
  };

  standaloneContainer =
    (lib.nixosSystem {
      inherit system;
      modules = [
        {
          options.custom.user = lib.mkOption {
            type = lib.types.str;
            default = "test";
          };
        }
        ../modules/nixos/container.nix
        {
          networking.hostName = "container-only";
          system.stateVersion = "27.05";
          custom.system.container.enable = false;
        }
      ];
    }).config;

  hasFailedAssertion =
    prefix: cfg: lib.any (a: !a.assertion && lib.hasPrefix prefix a.message) cfg.assertions;
in
assert defaults.services.openssh.enable && defaults.services.openssh.openFirewall;
assert !defaults.services.openssh.startWhenNeeded;
assert !defaults.services.openssh.settings.PasswordAuthentication;
assert !defaults.services.openssh.settings.KbdInteractiveAuthentication;
assert defaults.services.openssh.settings.PermitRootLogin == "prohibit-password";
assert defaults.users.users.root.openssh.authorizedKeys.keys == adminKeys;
assert defaults.users.users.test.openssh.authorizedKeys.keys == adminKeys;
assert defaults.services.avahi.enable && defaults.services.avahi.openFirewall;
assert !defaults.services.avahi.settings.server.use-ipv6;
assert !defaults.services.avahi.settings.publish.disable-publishing;
assert defaults.services.avahi.settings.publish.publish-addresses;
assert defaults.services.avahi.settings.publish.publish-workstation;
assert !hasFailedAssertion "custom.system.ssh." defaults;

assert noRoot.services.openssh.settings.PermitRootLogin == "no";
assert noRoot.users.users.root.openssh.authorizedKeys.keys == [ ];
assert noRoot.users.users.test.openssh.authorizedKeys.keys == adminKeys;

assert !noMdns.services.avahi.enable;
assert noMdns.services.openssh.enable;
assert custom.users.users.root.openssh.authorizedKeys.keys == customKeys;
assert hasFailedAssertion "custom.system.ssh.authorizedKeys must not be empty" emptyKeys;
assert !hasFailedAssertion "custom.system.ssh." disabledEmpty;
assert !disabledEmpty.services.openssh.enable && !disabledEmpty.services.avahi.enable;

assert withBuilder.services.avahi.enable && withBuilder.services.avahi.openFirewall;
assert !withBuilder.services.avahi.settings.server.use-ipv6;
assert withBuilder.services.avahi.settings.publish.publish-workstation;
assert withBuilder.systemd.services ? remote-builder-mdns;
assert withBuilder.programs.ssh.knownHosts ? "junixsrv.local";
assert withBuilder.services.openssh.settings.PermitRootLogin == "prohibit-password";

assert withPrinting.services.printing.enable;
assert withPrinting.services.avahi.nssmdns4;
assert !withPrinting.services.avahi.settings.server.use-ipv6;
assert withPrinting.services.avahi.settings.publish.publish-workstation;

assert containerFollowsSsh.custom.system.container.authorizedKeys == customKeys;
assert standaloneContainer.custom.system.container.authorizedKeys == adminKeys;

pkgs.runCommand "ssh-option-combinations" { } ''
  mkdir -p "$out"
''
