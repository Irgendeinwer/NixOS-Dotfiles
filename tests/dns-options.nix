{
  nixpkgs,
  sopsModule,
  system,
  pkgs,
}:
let
  inherit (nixpkgs) lib;

  evalDns =
    {
      enable ? true,
      ipv6 ? true,
      withLan ? false,
      extraSettings ? { },
      extraConfig ? { },
    }:
    (lib.nixosSystem {
      inherit system;
      modules = [
        {
          options.custom.user = lib.mkOption {
            type = lib.types.str;
            default = "test";
          };
        }
        ../modules/nixos/dns.nix
        {
          networking.hostName = "dns-test";
          networking.useDHCP = false;
          networking.networkmanager.enable = true;
          system.stateVersion = "27.05";
          custom.system.dns.dnscrypt = {
            inherit enable ipv6 extraSettings;
          };
        }
      ]
      ++ lib.optionals withLan [
        sopsModule
        ../modules/nixos/ssh.nix
        ../modules/nixos/remote-builder.nix
        {
          custom.system.ssh.enable = true;
          custom.system.remoteBuilder = {
            enable = true;
            offload = false;
          };
        }
      ]
      ++ [ extraConfig ];
    }).config;

  disabled = evalDns { enable = false; };
  defaults = evalDns { };
  ipv4Only = evalDns {
    ipv6 = false;
    extraSettings = {
      cache_size = 8192;
      lb_strategy = "ph";
    };
  };
  integrated = evalDns { withLan = true; };
  mdnsOnly = evalDns {
    enable = false;
    withLan = true;
    extraConfig.custom.system.dns.mdns.enable = true;
  };
  mdnsStandalone = evalDns {
    enable = false;
    extraConfig.custom.system.dns.mdns.enable = true;
  };
  resolvedConflict = evalDns {
    extraConfig.services.resolved.enable = lib.mkForce true;
  };
  nmConflict = evalDns {
    extraConfig.networking.networkmanager.dns = lib.mkForce "default";
  };
  containerConflict = evalDns {
    extraConfig = {
      boot.isContainer = true;
      networking.networkmanager.enable = lib.mkForce false;
    };
  };

  hasFailedAssertion =
    prefix: cfg: lib.any (a: !a.assertion && lib.hasPrefix prefix a.message) cfg.assertions;
  defaultSettings = defaults.services.dnscrypt-proxy.settings;
  v4Settings = ipv4Only.services.dnscrypt-proxy.settings;
  nssHosts = integrated.system.nssDatabases.hosts;
  mdnsIndex = lib.lists.findFirstIndex (x: x == "mdns4_minimal [NOTFOUND=return]") (-1) nssHosts;
  dnsIndex = lib.lists.findFirstIndex (x: x == "dns") (-1) nssHosts;
in
assert !disabled.services.dnscrypt-proxy.enable;
assert disabled.networking.nameservers == [ ];
assert disabled.networking.networkmanager.dns == "default";
assert !(disabled.systemd.services ? dnscrypt-proxy);

assert defaults.services.dnscrypt-proxy.enable;
assert
  defaults.networking.nameservers == [
    "127.0.0.1"
    "::1"
  ];
assert defaults.networking.networkmanager.dns == "none";
assert !defaults.services.resolved.enable;
assert
  defaultSettings.listen_addresses == [
    "127.0.0.1:53"
    "[::1]:53"
  ];
assert defaultSettings.ipv4_servers && defaultSettings.ipv6_servers;
assert defaultSettings.dnscrypt_servers && defaultSettings.doh_servers;
assert defaultSettings.require_dnssec && defaultSettings.require_nolog;
assert !defaultSettings.require_nofilter;
assert defaultSettings.ignore_system_dns;
assert
  defaultSettings.bootstrap_resolvers == [
    "9.9.9.9:53"
    "149.112.112.112:53"
  ];
assert
  defaultSettings.server_names == [
    "quad9-dnscrypt-ip4-filter-pri"
    "quad9-doh-ip4-port443-filter-pri"
    "quad9-dnscrypt-ip6-filter-pri"
    "quad9-doh-ip6-port443-filter-pri"
  ];
assert lib.all (lib.hasPrefix "quad9-") defaultSettings.server_names;
assert
  defaultSettings.sources.public-resolvers.minisign_key
  == "RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3";
assert
  !(lib.elem 53 defaults.networking.firewall.allowedTCPPorts)
  && !(lib.elem 53 defaults.networking.firewall.allowedUDPPorts);
assert !defaults.services.avahi.enable;
assert !hasFailedAssertion "custom.system.dns.dnscrypt" defaults;

assert v4Settings.ipv4_servers && !v4Settings.ipv6_servers;
assert
  v4Settings.server_names == [
    "quad9-dnscrypt-ip4-filter-pri"
    "quad9-doh-ip4-port443-filter-pri"
  ];
# Upstream transport is IPv4-only here; AAAA answers are not blocked.
assert !(v4Settings.block_ipv6 or false);
assert v4Settings.cache_size == 8192 && v4Settings.lb_strategy == "ph";
assert
  v4Settings.sources.public-resolvers.cache_file == "/var/lib/dnscrypt-proxy/public-resolvers.md";

# dnscrypt plus Avahi and remote-builder keep working with resolved off.
assert integrated.services.avahi.enable;
assert integrated.services.avahi.nssmdns4 && !integrated.services.avahi.nssmdns6;
assert
  integrated.systemd.services ? dnscrypt-proxy && integrated.systemd.services ? remote-builder-mdns;
assert integrated.environment.etc.hosts.mode == "0644";
assert lib.elem "files" nssHosts && mdnsIndex >= 0 && dnsIndex >= 0 && mdnsIndex < dnsIndex;
assert !hasFailedAssertion "custom.system." integrated;

# mDNS can be enabled independently, with DHCP DNS and the builder sync intact.
assert mdnsOnly.services.avahi.enable && mdnsOnly.services.avahi.nssmdns4;
assert !mdnsOnly.services.dnscrypt-proxy.enable;
assert !mdnsOnly.services.resolved.enable;
assert !(mdnsOnly.systemd.services ? dnscrypt-proxy);
assert mdnsOnly.networking.networkmanager.dns == "default";
assert mdnsOnly.networking.nameservers == [ ];
assert mdnsOnly.systemd.services ? remote-builder-mdns;
assert lib.elem "files" mdnsOnly.system.nssDatabases.hosts;
assert lib.elem "mdns4_minimal [NOTFOUND=return]" mdnsOnly.system.nssDatabases.hosts;
assert mdnsStandalone.services.avahi.enable && mdnsStandalone.services.avahi.nssmdns4;
assert !mdnsStandalone.services.dnscrypt-proxy.enable;
assert !disabled.services.avahi.nssmdns4;

assert hasFailedAssertion "custom.system.dns.dnscrypt requires services.resolved.enable = false"
  resolvedConflict;
assert hasFailedAssertion "custom.system.dns.dnscrypt requires networking.networkmanager.dns"
  nmConflict;
assert hasFailedAssertion "custom.system.dns.dnscrypt is for non-container hosts" containerConflict;

pkgs.runCommand "dns-option-combinations" { } ''
  mkdir -p "$out"
''
