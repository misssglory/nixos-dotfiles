{ pkgs, ... }:

{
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
}
