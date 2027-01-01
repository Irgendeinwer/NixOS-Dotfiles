{
  config,
  inputs,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  user = osConfig.custom.user;
  lrcgetDb = "${config.xdg.dataHome}/net.lrclib.lrcget/db.sqlite3";
in
{
  home.username = user;
  home.homeDirectory = "/home/${user}";

  imports = [
    ../../modules/home-manager
    ../../modules/profiles/zen
  ];

  home.packages = [
    pkgs.custom.lrcget-export-yaml
  ];

  # Keep the browser's registry location even when adoption is disabled.
  programs.zen-browser.configPath = ".zen";
  custom.desktop.zen.profilePath = "mpjpva0z.default"; # See docs/zen-browser.md before adoption.

  # Custom options
  custom = {
    theme.wallpaper = {
      path = "${inputs.wallpaper}/video/neko-anime-girl-streamer-moewalls-com.mp4";
      backend = "mpvpaper";
    };
    audio.virtualSurround.enable = true;
  };

  # Export word-synced Lyricsfile YAML sidecars whenever LRCGET updates its DB
  # (kernel inotify watches DB and WAL directly; no idle daemon or timer).
  systemd.user.paths.lrcget-export-yaml = {
    Unit.Description = "Watch LRCGET database for Lyricsfile YAML exports";
    Path = {
      PathModified = [
        lrcgetDb
        "${lrcgetDb}-wal"
      ];
      TriggerLimitIntervalSec = 0;
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.services.lrcget-export-yaml = {
    Unit = {
      Description = "Export word-synced Lyricsfile YAML sidecars from LRCGET";
      ConditionPathExists = lrcgetDb;
      OnFailure = [ "notify-failure@%N.service" ];
      StartLimitIntervalSec = 0;
    };
    Service = {
      Type = "oneshot";
      Environment = [
        "XDG_DATA_HOME=${config.xdg.dataHome}"
        "XDG_STATE_HOME=${config.xdg.stateHome}"
      ];
      # Coalesce rapid commits during bulk downloads before reading the DB.
      ExecStartPre = "${lib.getExe' pkgs.coreutils "sleep"} 8";
      ExecStart = "${lib.getExe pkgs.custom.lrcget-export-yaml} --update-managed --quiet --recheck-sec 2";
      Nice = 19;
      IOSchedulingClass = "idle";
      NoNewPrivileges = true;
      PrivateTmp = true;
      UMask = "0022";
    };
  };

  home.stateVersion = "24.05";
}
