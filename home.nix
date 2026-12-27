{ config, lib, pkgs, unstable, ocr-text, chatgpt-ctl, wcc, hermes-agent, ... }:

let
  system = pkgs.stdenv.hostPlatform.system;

  ocrTextScreenshot = ocr-text.packages.${system}.screenshot-ocr;
  chatgptCtl = chatgpt-ctl.packages.${system}.chatgpt-ctl;
  wccPkg = wcc.packages.${system}.wcc;

  # ------------------------------------------------------------
  # ANIMATED WALLPAPER
  # ------------------------------------------------------------

  wallpaper =

    if builtins.pathExists ./assets/wallpaper.gif then

      pkgs.runCommand "wallpaper-amd-1280x800.mp4" {
        nativeBuildInputs = [ pkgs.ffmpeg ];
      } ''
        ffmpeg \
          -hide_banner \
          -loglevel error \
          -ignore_loop 1 \
          -i ${./assets/wallpaper.gif} \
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

    else if builtins.pathExists ./assets/wallpaper.mp4 then

      ./assets/wallpaper.mp4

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
  # PERSISTENT COLOR TEMPERATURE
  # ------------------------------------------------------------

  colorTemperature = pkgs.writeShellScriptBin "wlsunset-temperature" ''
    set -euo pipefail

    state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/wlsunset"
    state_file="$state_dir/temperature"

    default_temperature=3000
    min_temperature=1000
    max_temperature=6500
    step=100

    read_temperature() {
      local value="$default_temperature"

      if [[ -r "$state_file" ]]; then
        value=$(${pkgs.coreutils}/bin/cat "$state_file")
      fi

      if [[ ! "$value" =~ ^[1-9][0-9]{3}$ ]] ||
         (( value < min_temperature || value > max_temperature )); then
        value="$default_temperature"
      fi

      printf '%s\n' "$value"
    }

    action="''${1:-get}"

    case "$action" in
      run)
        temperature=$(read_temperature)

        # Both temperatures are practically identical.
        # Avoids automatic day/night changes.
        exec ${pkgs.wlsunset}/bin/wlsunset \
          -t "$temperature" \
          -T "$((temperature + 1))"
        ;;

      get)
        read_temperature
        exit 0
        ;;

      warmer|cooler|reset|set)
        ;;

      *)
        echo "Usage:"
        echo "  wlsunset-temperature get"
        echo "  wlsunset-temperature warmer"
        echo "  wlsunset-temperature cooler"
        echo "  wlsunset-temperature set 4000"
        echo "  wlsunset-temperature reset"
        exit 2
        ;;
    esac

    ${pkgs.coreutils}/bin/mkdir -p "$state_dir"

    # Prevent concurrent key presses from overwriting each other.
    exec 9>"$state_dir/lock"
    ${pkgs.util-linux}/bin/flock -x 9

    temperature=$(read_temperature)

    case "$action" in
      warmer)
        temperature=$((temperature - step))
        ;;

      cooler)
        temperature=$((temperature + step))
        ;;

      reset)
        temperature=6500
        ;;

      set)
        requested="''${2:-}"

        if [[ ! "$requested" =~ ^[1-9][0-9]{3}$ ]]; then
          echo "Expected a temperature in kelvin." >&2
          exit 2
        fi

        temperature="$requested"
        ;;
    esac

    if (( temperature < min_temperature )); then
      temperature="$min_temperature"
    fi

    if (( temperature > max_temperature )); then
      temperature="$max_temperature"
    fi

    # Atomic write.
    temp_file=$(
      ${pkgs.coreutils}/bin/mktemp "$state_dir/.temperature.XXXXXX"
    )

    printf '%s\n' "$temperature" > "$temp_file"

    ${pkgs.coreutils}/bin/mv -f \
      "$temp_file" "$state_file"

    ${pkgs.systemd}/bin/systemctl --user restart \
      desktop-color-temperature.service

    ${pkgs.libnotify}/bin/notify-send \
      -r 5241 \
      -t 1500 \
      "Color temperature" \
      "$temperature K" || true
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

  # ------------------------------------------------------------
  # GITHUB SHELL HELPER
  # ------------------------------------------------------------

  ghMergeLatest = ''
    gh-merge-latest() {
      local latest pr is_draft answer

      if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "-y" ) ]]; then
        printf 'Usage: gh-merge-latest [-y]\n' >&2
        return 2
      fi

      latest=$(gh pr list --state open --base main \
        --limit 1 --json number,isDraft \
        --jq '.[] | [.number, .isDraft] | @tsv') || return 1

      IFS=$'\t' read -r pr is_draft <<< "$latest"

      if [[ -z "$pr" ]]; then
        echo "No open PRs targeting main."

      elif [[ $# -eq 1 ]]; then
        printf 'Squash-merging PR #%s and deleting its branch.\n' "$pr"

        if [[ "$is_draft" == true ]]; then
          GH_PROMPT_DISABLED=1 gh pr ready "$pr" || return "$?"
        fi

        GH_PROMPT_DISABLED=1 gh pr merge "$pr" \
          --squash --delete-branch || return "$?"

      else

        if [[ "$is_draft" == true ]]; then
          printf 'PR #%s is a draft. Run gh pr ready %s when it is ready for review.\n' \
            "$pr" "$pr" >&2
          return 1
        fi

        gh pr view "$pr" || return 1

        printf 'Squash-merge PR #%s and delete its branch? [y/N] ' "$pr"

        IFS= read -r answer || return 1

        [[ "$answer" == "y" ]] || return 0

        gh pr merge "$pr" \
          --squash --delete-branch || return "$?"
      fi

      if [[ "$(git branch --show-current)" == main ]]; then
        git pull --ff-only --no-rebase origin main
      else
        git fetch origin main
      fi
    }
  '';

in
{
  imports = [
    ./modules/neovim.nix
  ];

  home.username = "mg";
  home.homeDirectory = "/home/mg";

  # ------------------------------------------------------------
  # GIT / GITHUB
  # ------------------------------------------------------------

  programs.git = {
    enable = true;

    userName = "Dmitriy L";
    userEmail = "xhaustlesss@gmail.com";

    ignores = [
      "*.swp"
      ".DS_Store"
      "*.bkp"
      ".chatgpt-ctl-downloads"
    ];

    aliases = {
      co = "checkout";
    };

    extraConfig = {
      pull.rebase = "false";
      init.defaultBranch = "main";
    };
  };

  programs.gh = {
    enable = true;

    package = pkgs.symlinkJoin {
      name = "gh-with-sops";
      paths = [ pkgs.gh ];

      nativeBuildInputs = [ pkgs.makeWrapper ];

      meta.mainProgram = "gh";

      postBuild = ''
        wrapProgram "$out/bin/gh" --run '
          if [[ -z "''${GH_TOKEN:-}" &&
                -z "''${GITHUB_TOKEN:-}" &&
                -r /run/secrets/github_pat ]]; then
            GH_TOKEN="$(< /run/secrets/github_pat)"
            export GH_TOKEN
          fi
        '
      '';
    };
  };

  services.ssh-agent.enable = true;

  # ------------------------------------------------------------
  # HYPRLAND
  # ------------------------------------------------------------

  xdg.configFile."hypr/hyprland.conf" = {
    source = ./config/hypr/hyprland.conf;
    force = true;
  };

  # ------------------------------------------------------------
  # SHELL ALIASES
  # ------------------------------------------------------------

  home.shellAliases = {
    retriever-status =
      "systemctl status rust-link-retriever";

    retriever-logs =
      "journalctl -u rust-link-retriever -f";

    retriever-restart =
      "sudo systemctl restart rust-link-retriever";

    proxy-on = ''
      export http_proxy="http://localhost:8080"
      export https_proxy="http://localhost:8080"
      export HTTP_PROXY="http://localhost:8080"
      export HTTPS_PROXY="http://localhost:8080"
      export all_proxy="socks5://localhost:1080"
      export ALL_PROXY="socks5://localhost:1080"
      echo "Proxy enabled"
    '';

    proxy-off = ''
      unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY
      echo "Proxy disabled"
    '';

    proxy-status = ''
      echo "HTTP_PROXY: $HTTP_PROXY"
      echo "HTTPS_PROXY: $HTTPS_PROXY"
      echo "ALL_PROXY: $ALL_PROXY"
    '';

    ga = "git add -v";
    gb = "git branch";
    gc = "git commit -m";
    gca = "git commit --amend --no-edit";
    gcam = "git commit --amend -m";
    gco = "git checkout";
    gd = "git diff -w";
    gds = "git diff -w --staged";
    gl = "git log";
    gp = "git push origin";
    gpf = "git push origin --force";
    gra = "git rebase --abort";
    grb = "git rebase";
    grc = "git rebase --continue";
    grh = "git reset --hard";
    gri = "git rebase -i";
    grs = "git reset";
    gst = "git stash";
    gsp = "git stash pop";
    gs = "git status";

    gdc =
      "git diff -w -G'(^[^\\\\*# /])|(^#\\\\w)|(^\\\\s+[^\\\\*#/])'";

    ls = "lsd";

    cb = "wcc build";
    cr = "wcc run";

    crr = "cargo run -r";
    crd = "cargo run";
    cbd = "cargo build";
    cbb = "cargo build -r";

    pc4 = "proxychains4";

    cp = "cp -v";
    mv = "mv -v";
    rm = "rm -v";

    # Wallpaper service.

    wallpaper-on =
      "systemctl --user start animated-wallpaper.service";

    wallpaper-off =
      "systemctl --user stop animated-wallpaper.service";

    wallpaper-status =
      "systemctl --user status animated-wallpaper.service";

    wallpaper-logs =
      "journalctl --user -u animated-wallpaper.service -f";

    # Color temperature.

    temperature = "wlsunset-temperature";
    warmer = "wlsunset-temperature warmer";
    cooler = "wlsunset-temperature cooler";

    # Display refresh rate.

    display-60 =
      ''hyprctl keyword monitor "eDP-1,2560x1600@60,0x0,1.25"'';

    display-120 =
      ''hyprctl keyword monitor "eDP-1,2560x1600@120,0x0,1.25"'';
  };

  # ------------------------------------------------------------
  # PROXY HELPERS
  # ------------------------------------------------------------

  home.file.".local/bin/proxy-toggle" = {
    executable = true;

    text = ''
      #!/usr/bin/env bash

      if systemctl is-active --quiet xray-client; then
        echo "Stopping Xray proxy..."
        systemctl stop xray-client
      else
        echo "Starting Xray proxy..."
        systemctl start xray-client
      fi
    '';
  };

  home.file.".local/bin/xray-proxy" = {
    executable = true;

    text = ''
      #!/bin/bash

      if systemctl is-active --quiet xray-client; then
        echo "Stopping Xray client..."
        systemctl stop xray-client
      else
        echo "Starting Xray client..."
        systemctl start xray-client
      fi
    '';
  };

  # ------------------------------------------------------------
  # TERMINAL TOOLS
  # ------------------------------------------------------------

  programs.zoxide = {
    enable = true;
    enableZshIntegration = true;
    enableBashIntegration = true;
  };

  programs.fzf = {
    enable = true;
    enableZshIntegration = true;
    enableBashIntegration = true;

    defaultOptions = [
      "--height=100%"
      "--border"
    ];
  };

  programs.btop = {
    enable = true;

    settings = {
      proc_info_smaps = true;
      proc_mem_bytes = true;
    };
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
        ExecStart = "${pkgs.waybar}/bin/waybar";
        Restart = "on-failure";
        RestartSec = 1;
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

    # Persistent manual color temperature.

    desktop-color-temperature = {
      Unit = {
        Description = "Persistent desktop color temperature";

        PartOf = [
          "graphical-session.target"
        ];
      };

      Service = {
        Type = "exec";

        ExecStart =
          "${colorTemperature}/bin/wlsunset-temperature run";

        Restart = "on-failure";
        RestartSec = 2;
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
  # RPC ENVIRONMENT
  # ------------------------------------------------------------

  home.file.".config/rpc/load-env.sh".text = ''
    _rpc_token_file="/run/secrets/publicnode/token"

    if [ -r "$_rpc_token_file" ]; then
      IFS= read -r _rpc_token < "$_rpc_token_file"

      _rpc_auth_url() {
        printf '%s/%s' "$1" "$_rpc_token"
      }

      export RH_RPC_URL="$(_rpc_auth_url https://robinhood-rpc.publicnode.com)"
      export RH_WS_URL="$(_rpc_auth_url wss://robinhood-rpc.publicnode.com)"

      export BSC_RPC_URL="$(_rpc_auth_url https://bsc-rpc.publicnode.com)"
      export BSC_WS_URL="$(_rpc_auth_url wss://bsc-rpc.publicnode.com)"

      export ETH_RPC_URL="$(_rpc_auth_url https://ethereum-rpc.publicnode.com)"
      export ETH_WS_URL="$(_rpc_auth_url wss://ethereum-rpc.publicnode.com)"

      export RPC_URL="$RH_RPC_URL"

      unset _rpc_token
      unset _rpc_token_file
      unset -f _rpc_auth_url
    fi
  '';

  # ------------------------------------------------------------
  # ZSH
  # ------------------------------------------------------------

  programs.zsh = {
    enable = true;
    enableCompletion = true;
    autosuggestion.enable = true;
    syntaxHighlighting.enable = true;

    oh-my-zsh = {
      enable = true;

      plugins = [
        "git"
      ];

      theme = "robbyrussell";
    };

    plugins = [
      {
        name = "fzf-zsh-plugin";
        src = pkgs.zsh-fzf-tab;
        file = "share/fzf-tab/fzf-tab.plugin.zsh";
      }
    ];

    initExtraBeforeCompInit = ''
      if ! ssh-add -l 2>/dev/null | grep -q 25519; then
        echo "Loading SSH keys..."

        for key in ~/.ssh/*25519*; do
          if [[ -f "$key" && "$key" != *.pub ]]; then
            ssh-add "$key"
          fi
        done
      fi

      if [ -f "${pkgs.zsh-powerlevel10k}/share/zsh-powerlevel10k/powerlevel10k.zsh-theme" ]; then
        source "${pkgs.zsh-powerlevel10k}/share/zsh-powerlevel10k/powerlevel10k.zsh-theme"
      fi
    '';

    initExtra = ''
      _hm_vars="$HOME/.local/state/nix/profiles/home-manager/home-path/etc/profile.d/hm-session-vars.sh"

      if [[ -r "$_hm_vars" ]]; then
        unset __HM_SESS_VARS_SOURCED
        source "$_hm_vars"
      fi

      unset _hm_vars

      [[ -f ~/.p10k.zsh ]] && source ~/.p10k.zsh

      eval "$(zoxide init zsh)"

      export XDG_CURRENT_DESKTOP=wlroots
      export XDG_SESSION_TYPE=wayland
      export QT_QPA_PLATFORM=wayland
      export SDL_VIDEODRIVER=wayland
      export CLUTTER_BACKEND=wayland
      export _JAVA_AWT_WM_NONREPARENTING=1

      source ${./scripts/hydra-zellij.zsh}
      source "$HOME/.config/rpc/load-env.sh"

      ${ghMergeLatest}
    '';
  };

  programs.bash = {
    enable = true;
    initExtra = ghMergeLatest;
  };

  home.sessionPath = [
    "$HOME/.local/bin"
  ];

  # ------------------------------------------------------------
  # WAYBAR
  # ------------------------------------------------------------

  home.file.".config/waybar" = {
    source = pkgs.fetchFromGitHub {
      owner = "misssglory";
      repo = "waybar-config";

      rev = "4147ea9163b1c4b90e363f8febb1593f1253a029";

      sha256 = "sha256-SDkLdXAkoFtsS2BuhSIl7MV+IqrxiEavXmHY+8rDisI=";
    };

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

  # ------------------------------------------------------------
  # PACKAGES
  # ------------------------------------------------------------

  home.packages = with pkgs; [

    # Existing packages.

    ocrTextScreenshot
    wl-clipboard
    grim
    slurp
    wmenu
    wlsunset
    pavucontrol
    networkmanagerapplet
    libnotify
    mako
    waybar
    foot
    swappy
    cliphist
    mpv
    wccPkg
    cliphistFuzzelRich
    chatgptCtl

    hermes-agent.packages.${system}.default

    # Animated wallpaper and video processing.

    ffmpeg
    mpvpaper

    wallpaperToggle
    colorTemperature

    # Audio, media and display control.

    brightnessctl
    wireplumber
    playerctl

    # AMD GPU and power diagnostics.

    libva-utils
    amdgpu_top
    pciutils
    powertop
    vulkan-tools
    mesa-demos

    # Utilities.

    jq
    socat

    # Chromium with SOCKS5 proxy.

    (
      pkgs.writeShellScriptBin "chromium-proxy" ''
        exec ${pkgs.ungoogled-chromium}/bin/chromium \
          --proxy-server="socks5://localhost:1080" \
          --user-data-dir="$HOME/.config/chromium-proxy" \
          --no-default-browser-check \
          "$@"
      ''
    )

    # Chromium without proxy.

    (
      pkgs.writeShellScriptBin "chromium-regular" ''
        exec ${pkgs.ungoogled-chromium}/bin/chromium \
          --user-data-dir="$HOME/.config/chromium" \
          --no-default-browser-check \
          "$@"
      ''
    )
  ];

  # ------------------------------------------------------------
  # ENVIRONMENT VARIABLES
  # ------------------------------------------------------------

  home.sessionVariables = {
    CHATGPT_DATABASE_URL =
      "postgres://chatgpt:chatgpt@127.0.0.1:5432/chatgpt_history";

    HERMES_HOME =
      "/home/mg/.hermes";

    PONS_DB_PASSWORD =
      "change_later";

    PONS_DATABASE_URL =
      "postgresql://pons_watcher_cache:change_later@127.0.0.1:5432/pons_watcher_cache";

    HYDRA_ZELLIJ_RUNV =
      "0";
  };

  # ------------------------------------------------------------
  # CUSTOM SCRIPTS / COMPLETIONS
  # ------------------------------------------------------------

  xdg.dataFile."zsh/site-functions/_chatgpt-ctl" = {
    source =
      "${chatgptCtl}/share/zsh/site-functions/_chatgpt-ctl";
  };

  home.file.".local/bin/hydra-zellij" = {
    source = ./scripts/hydra-zellij.sh;
    executable = true;
    force = true;
  };

  xdg.configFile."fuzzel/fuzzel.ini" = {
    source = "${cliphistFuzzelRichSrc}/fuzzel.ini";
  };

  xdg.configFile."cliphist/config" = {
    source = ./config/cliphist/config;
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

  home.stateVersion = "26.05";
}
