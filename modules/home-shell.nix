{ pkgs, ... }:

let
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

      source ${../scripts/hydra-zellij.zsh}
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

  home.file.".local/bin/hydra-zellij" = {
    source = ../scripts/hydra-zellij.sh;
    executable = true;
    force = true;
  };
}
