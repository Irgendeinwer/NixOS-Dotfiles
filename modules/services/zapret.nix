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
        content = builtins.readFile ./nftables/zapret-and-quic.nft;
      };
    };
  };
}
