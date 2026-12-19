{
  config,
  lib,
  pkgs,
  ...
}:
let
  notifyFailedUnit = pkgs.writeShellApplication {
    name = "notify-failed-unit";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.libnotify
    ];
    text = ''
      unit="$1"
      uid="$(id -u)"
      runtime_dir="/run/user/$uid"
      bus="$runtime_dir/bus"

      # Skip gracefully if the target user has no active systemd/D-Bus session.
      [ -S "$bus" ] || exit 0

      export XDG_RUNTIME_DIR="$runtime_dir"
      export DBUS_SESSION_BUS_ADDRESS="unix:path=$bus"
      exec notify-send -u critical -a systemd "Unit failed: $unit" "See: journalctl -u $unit"
    '';
  };
in
{
  # Template service that units opt into with
  #   unitConfig.OnFailure = [ "notify-failure@%N.service" ];
  # to get a desktop notification when they fail. Critical urgency, so
  # mako shows it even in do-not-disturb mode. Only makes sense with a
  # graphical session, so it follows the desktop toggle; where the
  # template does not exist, OnFailure is ignored by systemd.
  config = lib.mkIf config.custom.desktop.enable {
    systemd.services."notify-failure@" = {
      description = "Desktop notification about the failed unit %i";
      serviceConfig = {
        Type = "oneshot";
        User = config.custom.user;
        ExecStart = "${lib.getExe notifyFailedUnit} %i";
      };
    };
  };
}
