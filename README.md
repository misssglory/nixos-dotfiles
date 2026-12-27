# Gemma 4 12B + TurboQuant (Vulkan) on NixOS

Source fork: https://github.com/TheTom/llama-cpp-turboquant
Pinned commit: `643956891dfdf51aecdbd05ca508dd21e21e8195` (feature/turboquant-kv-cache, 2026-10-22).

This bundle was authored against the user's flake.nix supplied October 27, 2026. If your flake has changed since then, only copy the `llama-turboquant` *input*, rather than overwriting the current whole file. The `.nix` files have not been compiled or evaluated on your NixOS host in this environment.

## Deploy

```bash
cd ~/nixos-dotfiles
cp flake.nix flake.nix.pre-turboquant
cp modules/llama-vulkan.nix modules/llama-vulkan.nix.pre-turboquant
# extract bundle and copy its two files into place
cp /PATH/TO/EXTRACTED/flake.nix ./flake.nix
cp /PATH/TO/EXTRACTED/modules/llama-vulkan.nix ./modules/llama-vulkan.nix
# your flake already passes `inputs` through `specialArgs`
git add flake.nix modules/llama-vulkan.nix
nix flake lock  # bring new input into flake.lock
# if you use pure flakes, stage the lock file
git add flake.lock
nix build .#llama-turboquant-vulkan -L  # compile the fork before switching the OS
sudo nixos-rebuild dry-build --flake .#nixos-btw -L
sudo nixos-rebuild switch --flake .#nixos-btw -L
sudo systemctl reset-failed llama-vulkan
sudo systemctl restart llama-vulkan
journalctl -fu llama-vulkan -o cat
```

The fork flake exports `packages.x86_64-linux.vulkan`. We call `.override { useWebUi = false; }` to avoid its optional npm-powered Web UI compilation. The systemd server uses the existing GGUF cache and the existing port 18080, so Hermes endpoint and model ID do not need to change.

## Verify

```bash
curl -i http://127.0.0.1:18080/health
curl -fsS http://127.0.0.1:18080/v1/models | jq .
curl -fsS http://127.0.0.1:18080/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"gemma4-12b","messages":[{"role":"user","content":"Say hello in one sentence."}],"max_tokens":64,"temperature":0}' | jq .

sudo journalctl -u llama-vulkan -b --no-pager | grep -Ei 'vulkan|cache|turbo|flash|buffer|context|error'
systemctl show llama-vulkan -p MemoryCurrent -p MemoryPeak -p NRestarts -p Result
```

## Context presets

- 120 Ki tokens: `contextTokens = 122880;` (120 x 1024)
- 128 Ki tokens: `contextTokens = 131072;`
- 144 Ki tokens: `contextTokens = 147456;`
- 160 Ki tokens: `contextTokens = 163840;`

Change `contextTokens`, rebuild, and match `model.context_length` in `/home/mg/.hermes/config.yaml` to exactly that value. Don't set Hermes's context greater than the actual server.

## TurboQuant levels

Start: `cacheTypeK = "q8_0"; cacheTypeV = "turbo4";`.

More aggressive: `cacheTypeK = "turbo4"; cacheTypeV = "turbo4";`.

Fork's docs say `turbo4` compresses each cache to about 4.125 bits per value (~3.9x vs F16). These numbers apply to cache tensor storage, not total process RAM. Two cache types must be measured independently; K compression can reduce quality. Turbo5 and turbo6 do **not** have complete native Vulkan support according to the fork docs.

Caution: Vulkan + TurboQuant had documented Gemma-family corrupt-output regressions and a historical Turbo4 shader-layout issue. Run short deterministic tests and at least one multi-turn long-context retrieval test before relying on Hermes tool-use correctness. Even a 160K configured context is not evidence that 160K tokens were processed successfully.

## Long-context test

Use the bundled standard-library-only script after the server is healthy:

```bash
python3 test_long_context.py --tokens 120000 --probe-only
python3 test_long_context.py --tokens 120000
# After setting contextTokens = 163840; and rebuilding:
python3 test_long_context.py --tokens 160000
```

The script measures raw corpus tokens via llama.cpp's `/tokenize`, then asks the model to retrieve a sentinel near the center. Chat-template and generation tokens add overhead; leave several thousand tokens of headroom. A successful test confirms this specific synthetic retrieval task, not all long-context tasks or reliability for agent tool calls.

## Rollback

```bash
cd ~/nixos-dotfiles
cp modules/llama-vulkan.nix.pre-turboquant modules/llama-vulkan.nix
# keep the new flake input if you like, or revert flake.nix to its saved version
cp flake.nix.pre-turboquant flake.nix
git add flake.nix modules/llama-vulkan.nix
sudo nixos-rebuild switch --flake .#nixos-btw -L
sudo systemctl restart llama-vulkan
```

You do not need to uninstall the vanilla `pkgs.llama-cpp-vulkan` globally; the systemd service explicitly points at the fork's binary.
