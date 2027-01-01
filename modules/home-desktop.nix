{ lib, pkgs, waybar-config, ... }:

let
  # ------------------------------------------------------------
  # ANIMATED WALLPAPER
  # ------------------------------------------------------------

  wallpaper =

    if builtins.pathExists ../assets/wallpaper.gif then

      pkgs.runCommand "wallpaper-amd-1280x800.mp4" {
        nativeBuildInputs = [ pkgs.ffmpeg ];
      } ''
        ffmpeg \
          -hide_banner \
          -loglevel error \
          -ignore_loop 1 \
          -i ${../assets/wallpaper.gif} \
          -vf "fps=12,scale=1280:800:force_original_aspect_ratio=increase:flags=lanczos,crop=1280:800,setsar=1,format=yuv420p" \
          -c:v libx264 \
          -preset slow \
          -crf 23 \
          -profile:v main \
          -g 24 \
          -bf 0 \
          -an -sn -dn \
          -movflags +faststart \
          -f mp4 "$out"
      ''

    else if builtins.pathExists ../assets/wallpaper.mp4 then

      ../assets/wallpaper.mp4

    else

      throw "Place wallpaper.gif or wallpaper.mp4 in assets/ beside home.nix.";

  mpvOptions = lib.concatStringsSep " " [
    "no-config"
    "no-audio"
    "loop-file=inf"
    "hwdec=vaapi"
    "interpolation=no"
    "scale=bilinear"
    "dscale=bilinear"
    "cscale=bilinear"
    "correct-downscaling=no"
    "deband=no"
  ];

  wallpaperLauncher = pkgs.writeShellScript "animated-wallpaper" ''
    exec ${pkgs.mpvpaper}/bin/mpvpaper \
      -p \
      -o ${lib.escapeShellArg mpvOptions} \
      eDP-1 \
      ${wallpaper}
  '';

  wallpaperToggle = pkgs.writeShellScriptBin "wallpaper-toggle" ''
    set -e

    if ${pkgs.systemd}/bin/systemctl --user is-active \
        --quiet animated-wallpaper.service; then

      ${pkgs.systemd}/bin/systemctl --user stop \
        animated-wallpaper.service

      ${pkgs.libnotify}/bin/notify-send \
        "Animated wallpaper" "Disabled" || true

    else

      ${pkgs.systemd}/bin/systemctl --user start \
        animated-wallpaper.service

      ${pkgs.libnotify}/bin/notify-send \
        "Animated wallpaper" "Enabled" || true

    fi
  '';

  # ------------------------------------------------------------
  # CLIPBOARD HISTORY
  # ------------------------------------------------------------

  cliphistFuzzelRichSrc = pkgs.fetchFromGitHub {
    owner = "misssglory";
    repo = "cliphist-fuzzel-rich-rs";

    rev = "a1919ace41064d7f45b3f7faeaab1061dccef4d0";

    sha256 =
      "sha256-Abi2CnWUTZwpOIwcM2kfR5FTbqlVrooBYSv4EjKb2js=";
  };

  cliphistFuzzelRich = pkgs.rustPlatform.buildRustPackage {
    pname = "cliphist-fuzzel-rich";
    version = "0.1.0";

    src = cliphistFuzzelRichSrc;

    cargoLock.lockFile =
      "${cliphistFuzzelRichSrc}/Cargo.lock";
  };

in
{
  # ------------------------------------------------------------
  # HYPRLAND
  # ------------------------------------------------------------

  xdg.configFile."hypr/hyprland.conf" = {
    source = ../config/hypr/hyprland.conf;
    force = true;
  };

  # ------------------------------------------------------------
  # SYSTEMD USER SERVICES
  # ------------------------------------------------------------

  systemd.user.services = {

    waybar = {
      Unit = {
        Description = "Waybar status bar";
        PartOf = [ "graphical-session.target" ];
      };

      Service = {
        # ExecStart is provided by modules/desktop-display.nix, which adds
        # the display-control commands to Waybar's PATH.
        Restart =
          "on-failure";

        RestartSec =
          1;
      };

      Install.WantedBy = [
        "graphical-session.target"
      ];
    };

    mako = {
      Unit = {
        Description = "Mako notification daemon";
        PartOf = [ "graphical-session.target" ];
      };

      Service = {
        ExecStart = "${pkgs.mako}/bin/mako";
        Restart = "on-failure";
        RestartSec = 1;
      };

      Install.WantedBy = [
        "graphical-session.target"
      ];
    };

    cliphist-watcher = {
      Unit = {
        Description = "Cliphist clipboard watcher";
        PartOf = [ "graphical-session.target" ];
      };

      Service = {
        Type = "exec";

        ExecStart =
          "${pkgs.bash}/bin/bash -lc '${pkgs.wl-clipboard}/bin/wl-paste --watch ${pkgs.cliphist}/bin/cliphist store'";

        Restart = "on-failure";
      };

      Install.WantedBy = [
        "graphical-session.target"
      ];
    };
    # AMD VA-API accelerated animated wallpaper.

    animated-wallpaper = {
      Unit = {
        Description = "AMD VA-API animated wallpaper";

        PartOf = [
          "graphical-session.target"
        ];
      };

      Service = {
        Type = "exec";

        ExecStart = "${wallpaperLauncher}";

        Environment = [
          "LIBVA_DRIVER_NAME=radeonsi"
        ];

        Restart = "on-failure";
        RestartSec = 3;

        Nice = 10;
      };

      Install.WantedBy = [
        "graphical-session.target"
      ];
    };

  };

  systemd.user.targets.graphical-session = {
    Unit = {
      Description = "Graphical session";

      Wants = [
        "waybar.service"
        "mako.service"
        "cliphist-watcher.service"
        "animated-wallpaper.service"
        "desktop-color-temperature.service"
      ];
    };
  };

  # ------------------------------------------------------------
  # WAYBAR
  # ------------------------------------------------------------

  home.file.".config/waybar" = {
    source = waybar-config.outPath;
    recursive = true;
  };

  # ------------------------------------------------------------
  # ALACRITTY
  # ------------------------------------------------------------

  programs.alacritty = {
    enable = true;

    settings = {
      window = {
        opacity = 0.5;
        decorations = "full";
        dynamic_title = true;
      };

      font = {
        normal = {
          family = "JetBrainsMono Nerd Font";
          style = "Regular";
        };

        size = 13.0;
      };

      colors = {
        primary = {
          background = "0x000000";
          foreground = "0xcdd6f4";
        };

        normal = {
          black = "0x45475a";
          red = "0xf38ba8";
          green = "0xa6e3a1";
          yellow = "0xf9e2af";
          blue = "0x89b4fa";
          magenta = "0xf5c2e7";
          cyan = "0x94e2d5";
          white = "0xbac2de";
        };

        bright = {
          black = "0x585b70";
          red = "0xf38ba8";
          green = "0xa6e3a1";
          yellow = "0xf9e2af";
          blue = "0x89b4fa";
          magenta = "0xf5c2e7";
          cyan = "0x94e2d5";
          white = "0xa6adc8";
        };

        cursor = {
          text = "0x000000";
          cursor = "0xcdd6f4";
        };
      };

      cursor = {
        style = {
          shape = "Beam";
        };
      };

      terminal.shell = {
        program = "${pkgs.zsh}/bin/zsh";
      };
    };
  };

  home.packages = with pkgs; [ cliphistFuzzelRich ffmpeg mpvpaper wallpaperToggle ];

  xdg.configFile."fuzzel/fuzzel.ini" = {
    source = "${cliphistFuzzelRichSrc}/fuzzel.ini";
  };

  xdg.configFile."cliphist/config" = {
    source = ../config/cliphist/config;
    force = true;
  };

  # ------------------------------------------------------------
  # DESKTOP ENTRIES
  # ------------------------------------------------------------

  xdg.desktopEntries = {
    ungoogled-chromium-proxy = {
      name = "Chromium Proxy";
      genericName = "Web Browser with SOCKS5 Proxy";

      exec = "chromium-proxy %U";
      icon = "chromium";
      terminal = false;

      categories = [
        "Network"
        "WebBrowser"
      ];

      mimeType = [
        "text/html"
        "text/xml"
        "application/xhtml+xml"
        "x-scheme-handler/http"
        "x-scheme-handler/https"
      ];

      startupNotify = true;
    };

    ungoogled-chromium-direct = {
      name = "Chromium Direct";
      genericName = "Web Browser without Proxy";

      exec = "chromium-regular %U";
      icon = "chromium";
      terminal = false;

      categories = [
        "Network"
        "WebBrowser"
      ];

      mimeType = [
        "text/html"
        "text/xml"
        "application/xhtml+xml"
        "x-scheme-handler/http"
        "x-scheme-handler/https"
      ];

      startupNotify = true;
    };
  };
}
