{ pkgs, ... }:

{
  services.rust-link-retriever.enable = true;

  systemd.services.rust-link-retriever = {
    path = [
      pkgs.stdenv.cc
      pkgs.pkg-config
    ];

    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "10s";
    };
  };
}