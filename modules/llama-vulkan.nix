# modules/llama-vulkan.nix
# llama.cpp TurboQuant fork, compiled with Vulkan, serving Gemma 4 12B.
{ pkgs, lib, inputs, ... }:

let
  # This fork exports a Vulkan package from its own flake.
  # Disable embedded Web UI to avoid downloading npm dependencies during build.
  llama = inputs.llama-turboquant.packages.${pkgs.stdenv.hostPlatform.system}.vulkan.override {
    useWebUi = false;
  };

  model = "google/gemma-4-12B-it-qat-q4_0-gguf:Q4_0";

  # Stage 1: safer K precision, TurboQuant 4-bit V.
  # Stage 2: set cacheTypeK = "turbo4" for TurboQuant 4-bit K+V.
  cacheTypeK = "q8_0";
  cacheTypeV = "turbo4";

  # Start at 128 Ki tokens. Later try 147456 (144 Ki) and 163840 (160 Ki).
  contextTokens = 131072;
in
{
  hardware.graphics.enable = true;
  environment.systemPackages = [ llama pkgs.vulkan-tools ];

  systemd.services.llama-vulkan = {
    description = "Gemma 4 12B llama.cpp TurboQuant Vulkan server";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];

    # Prevent infinite restart loops during experimental backend failures.
    unitConfig = {
      StartLimitIntervalSec = "120s";
      StartLimitBurst = 3;
    };

    environment.LLAMA_CACHE = "/home/mg/.cache/llama.cpp";
    serviceConfig = {
      Type = "simple";
      User = "mg";
      Group = "users";
      SupplementaryGroups = [ "video" "render" ];
      ExecStart = lib.escapeShellArgs [
        "${llama}/bin/llama-server"
        "-hf" model
        # Current projector is not compatible with all builds; text-only Hermes.
        "--no-mmproj"
        "--host" "127.0.0.1"
        "--port" "18080"
        "--ctx-size" (toString contextTokens)
        "--parallel" "1"
        "--n-gpu-layers" "99"
        "--flash-attn" "on"
        "--cache-type-k" cacheTypeK
        "--cache-type-v" cacheTypeV
        "--alias" "gemma4-12b"
        "--jinja"
      ];
      Restart = "on-failure";
      RestartSec = "10s";
    };
  };
}
