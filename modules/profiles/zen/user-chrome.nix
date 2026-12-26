{ palette }:
let
  urlbarBackground = if palette.bg_current_word != null then palette.bg_current_word else palette.bg1;
in
''
  /* Palette colors plus matte urlbar and quiet selected-tab styling. */
  :root {
    --zen-primary-color: ${palette.accent} !important;
    --zen-colors-primary: ${palette.bg1} !important;
    --zen-colors-secondary: ${palette.bg3} !important;
    --zen-colors-tertiary: ${palette.bg0} !important;
    --zen-colors-border: ${palette.bg5} !important;
    --zen-colors-primary-foreground: ${palette.fg0} !important;
    --zen-colors-input-bg: ${palette.bg1} !important;
    --zen-dialog-background: ${palette.bg1} !important;
    --zen-toolbar-element-bg: ${palette.bg1} !important;
    --zen-toolbar-element-bg-hover: ${palette.bg3} !important;
    --zen-urlbar-background: ${urlbarBackground} !important;
    --toolbar-color: ${palette.fg0} !important;
    --toolbar-field-background-color: ${urlbarBackground} !important;
    --toolbar-field-color: ${palette.fg0} !important;
    --toolbar-field-focus-background-color: ${urlbarBackground} !important;
    --lwt-text-color: ${palette.fg0} !important;
    --arrowpanel-background: ${palette.bg1} !important;
    --arrowpanel-color: ${palette.fg0} !important;
  }

  /* Neutralize the localized workspace gradient while leaving private-window highlighting intact. */
  :root:not([privatebrowsingmode="temporary"]),
  :root:not([privatebrowsingmode="temporary"]) .zen-browser-generic-background {
    --zen-main-browser-background: ${palette.bg0} !important;
    --zen-main-browser-background-toolbar: ${palette.bg0} !important;
    --zen-navigator-toolbox-background: ${palette.bg0} !important;
    --zen-themed-toolbar-bg: ${palette.bg0} !important;
    --zen-themed-toolbar-bg-transparent: ${palette.bg0} !important;
    --toolbar-bgcolor: ${palette.bg0} !important;
    --lwt-accent-color: ${palette.bg_dim} !important;
  }

  :root:not([privatebrowsingmode="temporary"]) #zen-browser-background::after,
  :root:not([privatebrowsingmode="temporary"]) .zen-browser-generic-background::after {
    background-image: none !important;
    background-color: ${palette.bg0} !important;
    opacity: 1 !important;
  }

  /* Keep Super Url Bar matte and opaque against the chrome surface. */
  #urlbar-background {
    background-color: ${urlbarBackground} !important;
    border: 1px solid ${palette.bg5} !important;
    box-shadow: none !important;
  }

  #urlbar[focused="true"] > #urlbar-background,
  #urlbar[open] > #urlbar-background {
    border-color: ${palette.accent} !important;
  }

  /* Quiet selected-tab surface; the Better Active Tab mod keeps owning the accent bar. */
  .tabbrowser-tab[selected] .tab-background {
    background-color: ${palette.bg3} !important;
  }
''
