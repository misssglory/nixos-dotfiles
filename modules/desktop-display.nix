# Own the color-temperature daemon and shared scroll controller.
{ pkgs, lib, ... }:

let
  controller = pkgs.writeShellScriptBin "desktop-display" ''
    export PATH=${lib.makeBinPath [ pkgs.hyprland pkgs.hyprsunset pkgs.brightnessctl ]}:$PATH
    exec ${pkgs.python3}/bin/python3 ${../scripts/desktop-display.py} "$@"
  '';

  # Keep the existing command and state-file location so current bindings and
  # previously selected Kelvin values still work. No wlsunset restart is needed.
  temperature = pkgs.writeShellScriptBin "wlsunset-temperature" ''
    exec ${controller}/bin/desktop-display temperature "$@"
  '';

  scroll = pkgs.writeShellScriptBin "waybar-display-scroll" ''
    exec ${controller}/bin/desktop-display scroll "$@"
  '';

  waybarLauncher = pkgs.writeShellScript "waybar-with-display-controls" ''
    export PATH=${lib.makeBinPath [ temperature scroll pkgs.brightnessctl ]}:$PATH
    exec ${pkgs.waybar}/bin/waybar "$@"
  '';

in
{
  home.packages = [
    pkgs.hyprsunset
    pkgs.brightnessctl
    controller
    temperature
    scroll
  ];

  # Manual temperature only; timed profiles would override scroll changes.
  xdg.configFile."hypr/hyprsunset.conf".text = ''
    max-gamma = 100
  '';

  systemd.user.services.waybar.Service.ExecStart = "${waybarLauncher}";

  systemd.user.services.desktop-color-temperature = {
    Unit = {
      Description = "Persistent Hyprland display color temperature";
      PartOf = [ "graphical-session.target" ];
      # Only one compositor color-transform client should be active.
      Conflicts = [ "hyprsunset.service" "wlsunset.service" ];
    };

    Service = {
      Type = "exec";
      ExecStart = "${controller}/bin/desktop-display temperature run";
      Restart = "on-failure";
      RestartSec = 2;
    };

    Install.WantedBy = [ "graphical-session.target" ];
  };
}
