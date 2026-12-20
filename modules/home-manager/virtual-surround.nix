{
  config,
  lib,
  ...
}:
let
  cfg = config.custom.audio.virtualSurround;
  hrirWav = ../../assets/atmos.wav;
in
{
  options.custom.audio.virtualSurround = {
    enable = lib.mkEnableOption "HeSuVi virtual surround sink";
  };

  config = lib.mkIf cfg.enable {
    xdg.configFile."pipewire/pipewire.conf.d/99-hesuvi.conf".text =
      builtins.replaceStrings [ "@hrirWav@" ] [ "${hrirWav}" ] (
        builtins.readFile ./pipewire/99-hesuvi.conf
      );
  };
}
