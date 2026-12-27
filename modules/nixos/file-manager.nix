{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.custom.desktop.fileManager;
  hasNemoFileroller = pkgs ? nemo-fileroller;
  hasUnfold = pkgs ? unfold;

  # Exclude folder-color-switcher: it pulls Nautilus, MATE/Caja, libmateweather
  # (+114 MiB), localsearch, and apache-httpd while only styling Mint/Papirus icons.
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

  pdfThumbnailerExec = lib.getExe (
    pkgs.writeShellApplication {
      name = "junix-pdf-thumbnailer";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.poppler-utils
      ];
      text = ''
        size="$1"
        input="$2"
        output="$3"
        prefix="$(mktemp "$output.XXXXXX")"
        trap 'rm -f "$prefix" "$prefix.png"' EXIT
        pdftoppm -png -f 1 -l 1 -scale-to "$size" -singlefile -- "$input" "$prefix"
        mv -f "$prefix.png" "$output"
      '';
    }
  );

  pdfThumbnailer = pkgs.writeTextDir "share/thumbnailers/pdf.thumbnailer" ''
    [Thumbnailer Entry]
    TryExec=${pdfThumbnailerExec}
    Exec=${pdfThumbnailerExec} %s %i %o
    MimeType=application/pdf;application/x-pdf;
  '';

  dbusService = pkgs.writeTextDir "share/dbus-1/services/org.freedesktop.FileManager1.service" ''
    [D-BUS Service]
    Name=org.freedesktop.FileManager1
    Exec=${lib.getExe' cfg.package "nemo"} --no-default-window
  '';
in
{
  options.custom.desktop.fileManager = {
    enable = lib.mkEnableOption "Nemo file manager with extensions, GVfs, UDisks2, and thumbnails";

    package = lib.mkOption {
      type = lib.types.package;
      default = defaultPackage;
      defaultText = lib.literalExpression ''
        pkgs.nemo-with-extensions.override {
          useDefaultExtensions = false;
          extensions = [ nemo-emblems nemo-python nemo-fileroller ];
        }
      '';
      description = ''
        Nemo package with extensions (`nemo-emblems`, `nemo-python`, and
        `nemo-fileroller` when available; skips `folder-color-switcher` bloat).
      '';
    };

    thumbnails = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Install freedesktop thumbnailers (video, PDF, EPUB, Office/ODF,
          HEIF/AVIF, WebP, SVG) and link `/share/thumbnailers` for Nemo previews.
        '';
      };
    };

    setDefault = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Register `nemo.desktop` as the system-wide default handler for
        `inode/directory` and `application/x-gnome-saved-search`, and provide
        `org.freedesktop.FileManager1` D-Bus activation for `dbus-broker`.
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

  config = lib.mkIf cfg.enable {
    programs = {
      dconf.enable = lib.mkDefault true;
      gdk-pixbuf.modulePackages = lib.mkIf cfg.thumbnails.enable [
        pkgs.librsvg
        pkgs.webp-pixbuf-loader
      ];
    };

    services = {
      gvfs.enable = lib.mkIf (!config.boot.isContainer) (lib.mkDefault true);
      dbus.packages = lib.mkIf cfg.setDefault [ dbusService ];
    };

    environment = {
      systemPackages = [
        cfg.package
      ]
      ++ archivePackages
      ++ lib.optionals cfg.thumbnails.enable [
        pdfThumbnailer
        pkgs.ffmpegthumbnailer
        pkgs.gnome-epub-thumbnailer
        pkgs.libgsf
        pkgs.libheif.bin
        pkgs.libheif.out
      ];

      pathsToLink = [ "/share/nemo" ];
    };

    xdg.mime.defaultApplications = lib.mkIf cfg.setDefault {
      "inode/directory" = lib.mkDefault [ "nemo.desktop" ];
      "application/x-gnome-saved-search" = lib.mkDefault [ "nemo.desktop" ];
    };
  };
}
