{ pkgs, ocr-text, chatgpt-ctl, wcc, hermes-agent, ... }:

let
  system = pkgs.stdenv.hostPlatform.system;

  ocrTextScreenshot = ocr-text.packages.${system}.screenshot-ocr;
  chatgptCtl = chatgpt-ctl.packages.${system}.chatgpt-ctl;
  wccPkg = wcc.packages.${system}.wcc;

in
{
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
    chatgptCtl

    hermes-agent.packages.${system}.default




    # Audio, media and display control.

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


  xdg.dataFile."zsh/site-functions/_chatgpt-ctl" = {
    source =
      "${chatgptCtl}/share/zsh/site-functions/_chatgpt-ctl";
  };
}
