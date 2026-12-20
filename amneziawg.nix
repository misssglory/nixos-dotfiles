{ config, pkgs, ... }:

{
  boot.extraModulePackages = [
    config.boot.kernelPackages.amneziawg
  ];

  boot.kernelModules = [
    "amneziawg"
  ];

  environment.systemPackages = with pkgs; [
    amneziawg-tools
    amneziawg-go
    iproute2
    iptables
    openresolv
  ];

  networking.firewall.checkReversePath = "loose";
}

