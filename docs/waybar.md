# Waybar and display controls

## Update the configuration

The Waybar source is a non-flake `waybar-config` input. Both standalone and NixOS-integrated Home Manager receive the input, with `home.file.".config/waybar".source = waybar-config.outPath`.

Merge the companion Waybar change first, then update just its input:

```sh
nix flake update waybar-config
sudo nixos-rebuild build --flake .#nixos-btw
sudo nixos-rebuild switch --flake .#nixos-btw
systemctl --user restart desktop-color-temperature.service waybar.service
```

The first update adds the missing input to `flake.lock`; future updates only change its revision and NAR hash. Commit the lockfile after running the update. The existing `chatgpt-ctl` local path input requires this command to be run from the configured machine/checkout.

If you have the earlier hand-written Home Manager wallpaper/temperature setup in local changes, preserve unrelated customization while merging. Remove the older `colorTemperature` wrapper from `home.packages` and the hand-written `desktop-color-temperature.service` definition: the imported `modules/desktop-display.nix` now owns both. Remove any extra `ExecStart` for `waybar.service`, because this module provides the launcher with a reliable PATH. Keep your wallpaper service as-is.

Stop any manually launched `wlsunset` instance before restarting the service. Do not autostart a second hyprsunset/wlsunset service. The module owns `hypr/hyprsunset.conf` (manual mode, no timed profiles); back up any previous custom file.

## Controls

- `wlsunset-temperature get`, `set 3000`, `warmer`, `cooler`, `reset`.
- Super+Ctrl+Left/Right: −/+100 K. Super+Ctrl+0: reset.
- Waybar scrollwheel/touchpad: ±1% brightness OR ±100 K temperature, with per-gesture isolation.
- Reset applies the identity transform using `hyprctl hyprsunset identity`.
- The persisted temperature remains at `$XDG_STATE_HOME/wlsunset/temperature` (default `~/.local/state/wlsunset/temperature`).
- Existing Alt+Shift and Ctrl/Caps swap are unchanged.

`hyprsunset` is managed by one user service; scroll changes use IPC without process restarts. The script commits the desired Kelvin value only after an affirmative compositor reply. The bar displays that last successfully applied value, not arbitrary external hyprctl changes. Do not change gamma with other daemons while this service is active.

To diagnose:

```sh
systemctl --user status desktop-color-temperature.service waybar.service
journalctl --user -u desktop-color-temperature.service -b -n 50 --no-pager
wlsunset-temperature set 3200
wlsunset-temperature get
wlsunset-temperature reset
```

Run the controller's mocked regression tests:

```sh
python3 -m unittest discover -s tests -p test_desktop_display.py
```
