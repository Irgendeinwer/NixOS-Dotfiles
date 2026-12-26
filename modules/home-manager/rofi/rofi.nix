{
  config,
  lib,
  osConfig ? null,
  pkgs,
  ...
}:
let
  desktopEnabled = if osConfig != null then (osConfig.custom.desktop.enable or false) else true;
  themes = import ../../../lib/rofi-themes.nix {
    inherit pkgs;
    palette = config.custom.theme.palette;
  };
in
lib.mkIf desktopEnabled {
  programs.rofi = {
    enable = true;
    theme = "${themes.grid}";
    # Keep flat keys so Home Manager's rasi serializer stays compatible across versions.
    settings = {
      modes = "drun";
      font = "monospace 11";
      show-icons = true;
      terminal = "kitty";
      matching = "fuzzy";
      tokenize = true;
      case-sensitive = false;
      sort = true;
      sorting-method = "fzf";
      disable-history = false;
      hover-select = false;
      drun-match-fields = "name,generic,exec,categories,comment";
      drun-display-format = "{name}";
      display-drun = "Apps";
    }
    // lib.optionalAttrs (config.gtk.iconTheme != null) {
      icon-theme = config.gtk.iconTheme.name;
    };
  };
}
