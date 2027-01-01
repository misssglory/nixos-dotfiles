{ lib, pkgs, ... }:

let
  gshare = pkgs.writeShellApplication {
    name = "gshare";
    runtimeInputs = [ pkgs.python3 pkgs.rclone ];
    text = ''
      exec python3 ${../scripts/gshare.py} "$@"
    '';
  };

in
{
  home.packages = [ pkgs.rclone gshare ];

  systemd.user.services = {
    google-drive = {
      Unit = {
        Description = "Google Drive mount via rclone";
      };

      Service = {
        Type = "notify";

        Environment = [
          "PATH=/run/wrappers/bin:/run/current-system/sw/bin"
        ];

        ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p %h/GoogleDrive";

        ExecStart = builtins.concatStringsSep " " [
          "${pkgs.rclone}/bin/rclone"
          "mount gdrive: %h/GoogleDrive"
          "--config %h/.config/rclone/rclone.conf"
          "--cache-dir %h/.cache/rclone"
          "--vfs-cache-mode full"
          "--vfs-cache-max-size 5G"
          "--vfs-cache-max-age 24h"
          "--vfs-cache-min-free-space 2G"
          "--dir-cache-time 10m"
          "--poll-interval 30s"
          "--log-level INFO"
        ];

        Restart = "on-failure";
        RestartSec = "10s";
        TimeoutStopSec = "120s";
      };

      Install = {
        WantedBy = [ "default.target" ];
      };
    };
    gshare-cleanup = {
      Unit.Description = "Revoke expired Google Drive public shares";
      Service = {
        Type = "oneshot";
        ExecStart = "${gshare}/bin/gshare --reap";
      };
    };
  };

  systemd.user.timers.gshare-cleanup = {
    Unit.Description = "Check expired Google Drive public shares";
    Timer = {
      OnCalendar = "minutely";
      Persistent = true;
      AccuracySec = "1s";
      Unit = "gshare-cleanup.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  programs.zsh.initExtra = lib.mkAfter ''
    _gshare() {
      _arguments \
        '(-t --timeout --expire)'{-t,--timeout,--expire}'[Public access duration]:duration:(5m 15m 30m 1h 2h 6h 12h 24h 1d 7d)' \
        '1:Google Drive path:_files'
    }
    compdef _gshare gshare
  '';
}
