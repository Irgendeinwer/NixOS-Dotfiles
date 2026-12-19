{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.custom.services.zapret;
  zapretExclude = pkgs.writeText "zapret-exclude.txt" ''
    ipv64.de
  '';
in
{
  options.custom.services.zapret = {
    enable = lib.mkEnableOption "Zapret DPI bypass service with nftables rules";
  };

  config = lib.mkIf cfg.enable {
    services.zapret = {
      enable = true;
      configureFirewall = false;
      httpSupport = true;
      udpSupport = false;

      params = [
        "--hostlist-exclude=${zapretExclude}"
        "--dpi-desync=fake"
        "--dpi-desync-ttl=2"
      ];
    };

    networking.nftables = {
      enable = true;
      tables.zapret-and-quic = {
        family = "inet";
        content = ''
          chain output {
            type filter hook output priority 0; policy accept;

            # Bypass Zapret for local, private, link-local, and Tailscale (CGNAT) subnets
            ip daddr { 127.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16 } accept;
            ip6 daddr { ::1/128, fe80::/10, fd00::/8 } accept;

            # Block outbound HTTP/3 (QUIC) over UDP
            udp dport 443 reject

            # Queue only initial handshake/request packets to nfqws, skipping its marked fake packets
            meta mark and 0x40000000 == 0 tcp dport { 80, 443 } ct original packets 1-9 queue num 200 bypass
          }

          chain forward {
            type filter hook forward priority 0; policy accept;

            ip daddr { 127.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16 } accept;
            ip6 daddr { ::1/128, fe80::/10, fd00::/8 } accept;

            udp dport 443 reject

            meta mark and 0x40000000 == 0 tcp dport { 80, 443 } ct original packets 1-9 queue num 200 bypass
          }
        '';
      };
    };
  };
}
