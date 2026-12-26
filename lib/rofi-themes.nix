{
  pkgs,
  palette,
}:
let
  colors = ''
    * {
      bg-dim: ${palette.bg_dim};
      bg0: ${palette.bg0};
      bg1: ${palette.bg1};
      bg3: ${palette.bg3};
      bg5: ${palette.bg5};
      fg0: ${palette.fg0};
      fg1: ${palette.fg1};
      grey0: ${palette.grey0};
      grey1: ${palette.grey1};
      grey2: ${palette.grey2};
      red: ${palette.red};
      orange: ${palette.orange};
      yellow: ${palette.yellow};
      accent: ${palette.accent};
      bg-visual-red: ${palette.bg_visual_red};
      bg-visual-yellow: ${palette.bg_visual_yellow};
      surface: ${palette.bg1}e8;

      foreground: ${palette.grey0};
      background-color: transparent;
      highlight: underline bold ${palette.accent};
    }

  '';

  mkTheme = name: file: pkgs.writeText "rofi-${name}.rasi" (colors + builtins.readFile file);
in
{
  inherit colors;
  grid = mkTheme "grid" ../modules/home-manager/rofi/layout.rasi;
  list = mkTheme "list" ../modules/home-manager/rofi/list.rasi;
}
