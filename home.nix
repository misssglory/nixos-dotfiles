{ ... }:

{
  imports = [
    ./modules/neovim.nix
    ./modules/desktop-display.nix
    ./modules/home-git.nix
    ./modules/home-shell.nix
    ./modules/home-desktop.nix
    ./modules/home-packages.nix
    ./modules/home-google-drive.nix
  ];

  home.username = "mg";
  home.homeDirectory = "/home/mg";
  home.stateVersion = "26.05";
}
