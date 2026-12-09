{
  config,
  lib,
  ...
}:
let
  cfg = config.custom.system.dns;
  dnscfg = cfg.dnscrypt;
  quad9Ipv4 = [
    "quad9-dnscrypt-ip4-filter-pri"
    "quad9-doh-ip4-port443-filter-pri"
  ];
  quad9Ipv6 = [
    "quad9-dnscrypt-ip6-filter-pri"
    "quad9-doh-ip6-port443-filter-pri"
  ];
in
{
  options.custom.system.dns.mdns = {
    enable = lib.mkEnableOption "resolve .local via Avahi IPv4 NSS (nssmdns4)";
  };

  options.custom.system.dns.dnscrypt = {
    enable = lib.mkEnableOption "loopback dnscrypt-proxy with DNSSEC-validating Quad9 DNSCrypt and DoH upstreams";

    ipv6 = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Use IPv6 transport to upstream resolvers and include Quad9's IPv6
        stamps. This only selects upstream transport; AAAA queries are still
        answered over IPv4 when this is false.
      '';
    };

    serverNames = lib.mkOption {
      type = lib.types.nonEmptyListOf lib.types.str;
      default = quad9Ipv4 ++ lib.optionals dnscfg.ipv6 quad9Ipv6;
      defaultText = lib.literalExpression ''[ "quad9-dnscrypt-ip4-filter-pri" "quad9-doh-ip4-port443-filter-pri" ] ++ lib.optionals config.custom.system.dns.dnscrypt.ipv6 [ "quad9-dnscrypt-ip6-filter-pri" "quad9-doh-ip6-port443-filter-pri" ]'';
      description = ''
        Stamps from the signed `public-resolvers` list. Defaults to Quad9's
        primary malware-filtering, no-ECS DNSCrypt and DoH resolvers. Selected
        resolvers must offer DNSSEC and no logging.
      '';
    };

    bootstrapResolvers = lib.mkOption {
      type = lib.types.nonEmptyListOf lib.types.str;
      default = [
        "9.9.9.9:53"
        "149.112.112.112:53"
      ];
      description = "Plain-DNS endpoints used only to bootstrap resolver lists and DoH hostnames (`ignore_system_dns = true`).";
    };

    extraSettings = lib.mkOption {
      type = lib.types.attrs;
      default = { };
      example = lib.literalExpression ''{ cache_size = 8192; lb_strategy = "ph"; }'';
      description = ''
        Additional `services.dnscrypt-proxy.settings` tables/scalars merged
        with the defaults. Use `serverNames` and `bootstrapResolvers` to change
        those lists rather than appending through `extraSettings`.
      '';
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.mdns.enable {
      # Resolve LAN peers such as junixos.local via Avahi NSS, independent of
      # dnscrypt. /etc/hosts (files) and remote-builder's junixsrv.local sync
      # still apply for builder names.
      services.avahi.enable = lib.mkDefault true;
      services.avahi.nssmdns4 = lib.mkDefault true;
    })

    (lib.mkIf dnscfg.enable {
      assertions = [
        {
          assertion = !config.boot.isContainer;
          message = "custom.system.dns.dnscrypt is for non-container hosts; containers use custom.system.container's resolved + Quad9 nameservers.";
        }
        {
          assertion = !config.services.resolved.enable;
          message = "custom.system.dns.dnscrypt requires services.resolved.enable = false so loopback resolv.conf and Avahi/remote-builder mDNS stay consistent.";
        }
        {
          assertion =
            !config.networking.networkmanager.enable || config.networking.networkmanager.dns == "none";
          message = ''custom.system.dns.dnscrypt requires networking.networkmanager.dns = "none" when NetworkManager is enabled.'';
        }
      ];

      networking = {
        nameservers = [
          "127.0.0.1"
          "::1"
        ];
        networkmanager.dns = lib.mkDefault "none";
      };

      services.resolved.enable = lib.mkDefault false;

      # Resolve peers such as junixos.local via Avahi while resolved stays off;
      # /etc/hosts (files) and remote-builder's junixsrv.local sync still apply.
      # Also enabled independently via custom.system.dns.mdns.enable.
      services.avahi.nssmdns4 = lib.mkIf config.services.avahi.enable (lib.mkDefault true);

      services.dnscrypt-proxy = {
        enable = true;
        settings = lib.mkMerge [
          {
            listen_addresses = [
              "127.0.0.1:53"
              "[::1]:53"
            ];

            ipv4_servers = true;
            ipv6_servers = dnscfg.ipv6;
            dnscrypt_servers = true;
            doh_servers = true;

            require_dnssec = true;
            require_nolog = true;
            require_nofilter = false;

            bootstrap_resolvers = dnscfg.bootstrapResolvers;
            ignore_system_dns = true;
            server_names = dnscfg.serverNames;

            sources.public-resolvers = {
              urls = [
                "https://raw.githubusercontent.com/DNSCrypt/dnscrypt-resolvers/master/v3/public-resolvers.md"
                "https://download.dnscrypt.info/resolvers-list/v3/public-resolvers.md"
              ];
              cache_file = "/var/lib/dnscrypt-proxy/public-resolvers.md";
              minisign_key = "RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3";
            };
          }
          dnscfg.extraSettings
        ];
      };
    })
  ];
}
