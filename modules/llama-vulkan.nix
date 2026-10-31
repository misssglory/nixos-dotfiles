# modules/llama-vulkan.nix
{ pkgs, lib, inputs, ... }:

let
  llama =
    inputs.llama-turboquant.packages.${pkgs.stdenv.hostPlatform.system}.vulkan.override {
      useWebUi = false;
    };

  model = "google/gemma-4-12B-it-qat-q4_0-gguf:Q4_0";

  contextTokens = 131072;

  # Start with higher-precision K and TurboQuant 4-bit V.
  cacheTypeK = "q8_0";
  cacheTypeV = "turbo4";
in
{
  hardware.graphics.enable = true;

  environment.systemPackages = [
    llama
    pkgs.vulkan-tools
  ];

  systemd.services.llama-vulkan = {
    description = "Gemma 4 12B TurboQuant Vulkan inference server";

    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];

    unitConfig = {
      StartLimitIntervalSec = "120s";
      StartLimitBurst = 3;
    };

    environment = {
      LLAMA_CACHE = "/home/mg/.cache/llama.cpp";

      # Conservative setting to investigate AMDGPU ring timeouts.
      # Fork default is 100. Increase later if stable.
      GGML_VK_MAX_NODES_PER_SUBMIT = "1";
    };

    serviceConfig = {
      Type = "simple";

      User = "mg";
      Group = "users";

      SupplementaryGroups = [ "video" "render" ];

      ExecStart = lib.escapeShellArgs [
        "${llama}/bin/llama-server"

        "-hf" model
        "--no-mmproj"

        "--host" "127.0.0.1"
        "--port" "18080"

        "--ctx-size" (toString contextTokens)
        "--parallel" "1"

        # Reduce the size of individual Vulkan workloads.
        "--batch-size" "512"
        "--ubatch-size" "128"

        "--n-gpu-layers" "99"
        "--flash-attn" "on"

        "--cache-type-k" cacheTypeK
        "--cache-type-v" cacheTypeV

        "--load-mode" "mmap"

        "--alias" "gemma4-12b"
        "--jinja"
      ];

      Restart = "on-failure";
      RestartSec = "10s";
    };
  };
}