{
  config,
  lib,
  osConfig ? null,
  pkgs,
  ...
}:
let
  cfg = config.custom.desktop.fileManager;
  osFileManager = if osConfig != null then (osConfig.custom.desktop.fileManager or null) else null;

  fileManagerEnabled =
    if osConfig != null then osFileManager != null && (osFileManager.enable or false) else cfg.enable;

  package = if osFileManager != null then (osFileManager.package or cfg.package) else cfg.package;
  setDefault =
    if osFileManager != null then (osFileManager.setDefault or cfg.setDefault) else cfg.setDefault;
  terminal = if osFileManager != null then (osFileManager.terminal or cfg.terminal) else cfg.terminal;
  terminalExecArg =
    if osFileManager != null then
      (osFileManager.terminalExecArg or cfg.terminalExecArg)
    else
      cfg.terminalExecArg;

  hasNemoFileroller = pkgs ? nemo-fileroller;
  hasUnfold = pkgs ? unfold;

  defaultPackage = pkgs.nemo-with-extensions.override {
    useDefaultExtensions = false;
    extensions = [
      pkgs.nemo-emblems
      pkgs.nemo-python
    ]
    ++ lib.optional hasNemoFileroller pkgs.nemo-fileroller;
  };

  archivePackages =
    if hasNemoFileroller then [ pkgs.file-roller ] else lib.optional hasUnfold pkgs.unfold;
in
{
  options.custom.desktop.fileManager = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Enable Nemo graphical file manager in standalone Home Manager evaluations.";
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = defaultPackage;
      defaultText = lib.literalExpression ''
        pkgs.nemo-with-extensions.override {
          useDefaultExtensions = false;
          extensions = [ nemo-emblems nemo-python nemo-fileroller ];
        }
      '';
      description = "Nemo package used when running standalone Home Manager.";
    };

    setDefault = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Set `nemo.desktop` as the user default handler for `inode/directory`
        and `application/x-gnome-saved-search` in standalone Home Manager.
      '';
    };

    terminal = lib.mkOption {
      type = lib.types.nonEmptyStr;
      default = "kitty";
      description = "Terminal emulator executable configured for Nemo's Open in Terminal action.";
    };

    terminalExecArg = lib.mkOption {
      type = lib.types.str;
      default = "-e";
      description = "Command-line flag passed before commands launched in `terminal`.";
    };
  };

  config = lib.mkIf fileManagerEnabled {
    home.packages = lib.mkIf (osConfig == null) ([ package ] ++ archivePackages);

    xdg.mimeApps = lib.mkIf (osConfig == null && setDefault) {
      enable = lib.mkDefault true;
      defaultApplications = {
        "inode/directory" = lib.mkDefault [ "nemo.desktop" ];
        "application/x-gnome-saved-search" = lib.mkDefault [ "nemo.desktop" ];
      };
    };

    dconf.settings = {
      "org/cinnamon/desktop/applications/terminal" = {
        exec = lib.mkDefault terminal;
        exec-arg = lib.mkDefault terminalExecArg;
      };
      "org/nemo/preferences" = {
        date-format = lib.mkDefault "iso";
        show-advanced-permissions = lib.mkDefault true;
        show-full-path-titles = lib.mkDefault true;
        show-open-in-terminal-toolbar = lib.mkDefault true;
      };
    };
  };
}
