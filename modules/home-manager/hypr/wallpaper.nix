{
  config,
  lib,
  osConfig ? null,
  pkgs,
  ...
}:

with lib;

let
  cfg = config.custom.theme.wallpaper;

  # Hyprpaper and the event-based autopause helper are Hyprland-specific;
  # the mpvpaper wallpaper itself also works with compatible Wayland sessions.
  waylandEnabled =
    if osConfig != null then (osConfig.custom.desktop.wayland.enable or false) else true;
  hyprlandEnabled =
    if osConfig != null then (osConfig.custom.desktop.hyprland.enable or false) else true;
  plasmaEnabled =
    if osConfig != null then (osConfig.custom.desktop.plasma.enable or false) else false;

  # Binary references using Nix Best Practices
  hyprctl = getExe' pkgs.hyprland "hyprctl";
  mpvpaper = getExe pkgs.mpvpaper;
  socat = getExe pkgs.socat;
  jq = getExe pkgs.jq;

  # mpvpaper control socket
  mpvSocket = "${config.home.homeDirectory}/.cache/mpvpaper-ipc.sock";

  mpvFlags = [
    "--no-audio"
    "--loop"
    "--hwdec=auto-safe"
    "--vo=gpu"
    "--profile=fast"
    "--input-ipc-server=${mpvSocket}"
    "--no-osc"
    "--no-osd-bar"
  ];
in
{
  options.custom.theme.wallpaper = {
    path = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Path to the wallpaper file (image or video)";
    };
    backend = mkOption {
      type = types.enum [
        "hyprpaper"
        "mpvpaper"
      ];
      default = "hyprpaper";
      description = "hyprpaper for static images, mpvpaper for video loops.";
    };
  };

  config = mkMerge [
    {
      warnings =
        optional (cfg.path != null && plasmaEnabled)
          "custom.theme.wallpaper is ignored on KDE Plasma; set programs.plasma.workspace.wallpaper instead.";
    }
    (mkIf (cfg.path != null && !plasmaEnabled) (mkMerge [
      # 1. Hyprpaper (Static / Laptop)
      (mkIf (hyprlandEnabled && cfg.backend == "hyprpaper") {
        services.hyprpaper = {
          enable = true;
          settings = {
            splash = false;
            ipc = "on";
            wallpaper = [
              {
                monitor = "";
                path = "${cfg.path}";
              }
            ];
          };
        };
      })

      # 2. Mpvpaper (Video / Desktop)
      (mkIf (waylandEnabled && cfg.backend == "mpvpaper") {
        systemd.user.services.mpvpaper = {
          Unit = {
            Description = "mpvpaper video wallpaper daemon";
            # Desktop notification on failure (see notify-failure.nix)
            OnFailure = [ "notify-failure@%N.service" ];
            After = [ "graphical-session.target" ];
            PartOf = [ "graphical-session.target" ];
            ConditionPathExists = "${cfg.path}";
          };
          Service = {
            ExecStart = pkgs.writeShellScript "mpvpaper-start" ''
              ${getExe' pkgs.coreutils "mkdir"} -p "$(${getExe' pkgs.coreutils "dirname"} ${escapeShellArg mpvSocket})"
              exec ${mpvpaper} -o ${escapeShellArg (concatStringsSep " " mpvFlags)} '*' ${escapeShellArg cfg.path}
            '';
            Restart = "on-failure";
          };
          Install.WantedBy = [ "graphical-session.target" ];
        };

        systemd.user.services.mpvpaper-autopause = mkIf hyprlandEnabled {
          Unit = {
            Description = "Instant event-based auto-pause for mpvpaper";
            After = [
              "graphical-session.target"
              "mpvpaper.service"
            ];
            PartOf = [ "mpvpaper.service" ];
          };
          Service = {
            ExecStart = pkgs.writeShellScript "mpvpaper-autopause" (
              ''
                MPV_SOCK=${escapeShellArg mpvSocket}
                HYPRCTL=${escapeShellArg hyprctl}
                JQ=${escapeShellArg jq}
                SOCAT=${escapeShellArg socat}
                ID_BIN=${escapeShellArg (getExe' pkgs.coreutils "id")}
              ''
              + builtins.readFile ./scripts/mpvpaper-autopause.sh
            );
            Restart = "always";
            RestartSec = "3";
          };
          Install.WantedBy = [ "graphical-session.target" ];
        };
      })
    ]))
  ];
}
