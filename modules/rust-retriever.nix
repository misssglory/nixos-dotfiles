{ inputs, pkgs, ... }:

{
  imports = [
    inputs.rust-retriever.nixosModules.default
  ];

  services.rust-link-retriever.enable = true;

  # The current retriever launcher compiles Rust at startup.
  # Provide the C linker required by Rust build scripts.
  systemd.services.rust-link-retriever.path = [
    pkgs.stdenv.cc
    pkgs.pkg-config
  ];
}