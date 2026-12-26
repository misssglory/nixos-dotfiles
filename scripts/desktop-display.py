"""Persistent Hyprland color temperature and isolated Waybar scroll controls.

The state file is compatible with the earlier wlsunset-temperature helper.
Only successfully applied temperatures are persisted. The daemon is started
once per session; all changes afterwards use Hyprland IPC.
"""
import argparse
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

MIN_TEMP = 1000
MAX_TEMP = 6500
DEFAULT_TEMP = 3000
STEP = 100
# Claim one smooth-scrolling gesture for one module; allow separate gestures
# after a short quiet period. Avoid queues of stale input events.
GESTURE_SECONDS = 0.35
REPEAT_SECONDS = 0.075


def state_directory():
    root = os.environ.get("XDG_STATE_HOME") or str(Path.home() / ".local/state")
    return Path(root) / "wlsunset"


def clamp(value):
    return min(MAX_TEMP, max(MIN_TEMP, value))


def read_temperature(directory):
    try:
        value = int((directory / "temperature").read_text().strip())
        if MIN_TEMP <= value <= MAX_TEMP:
            return value
    except (OSError, ValueError):
        pass
    return DEFAULT_TEMP


def persist_temperature(directory, value):
    directory.mkdir(parents=True, exist_ok=True)
    fd, filename = tempfile.mkstemp(prefix=".temperature.", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as file:
            file.write(f"{value}\n")
        os.replace(filename, directory / "temperature")
    finally:
        if os.path.exists(filename):
            os.unlink(filename)


def ipc_command(value):
    # At neutral white, explicitly remove the compositor's color transform.
    if value == MAX_TEMP:
        return ["hyprctl", "hyprsunset", "identity"]
    return ["hyprctl", "hyprsunset", "temperature", str(value)]


def apply_temperature(value):
    command = ipc_command(value)
    # hyprctl can report compositor errors on stdout even with status 0.
    # Retry a briefly starting daemon, but never save a rejected change.
    error = "no reply"
    for attempt in range(4):
        try:
            result = subprocess.run(
                command, capture_output=True, text=True, timeout=1.0,
                check=False,
            )
            if result.returncode == 0 and result.stdout.strip().lower() == "ok":
                return
            error = (result.stdout + result.stderr).strip() or "no reply"
        except (OSError, subprocess.TimeoutExpired) as exc:
            error = str(exc)
        if attempt < 3:
            time.sleep(0.10)
    raise RuntimeError(f"hyprsunset rejected temperature change: {error}")


def change_temperature(directory, action, value=None, apply=apply_temperature):
    directory.mkdir(parents=True, exist_ok=True)
    with (directory / "lock").open("a+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        current = read_temperature(directory)
        if action == "warmer":
            target = clamp(current - STEP)
        elif action == "cooler":
            target = clamp(current + STEP)
        elif action == "reset":
            target = MAX_TEMP
        elif action == "set" and value is not None:
            target = clamp(value)
        else:
            raise ValueError(f"invalid temperature action: {action}")
        # A reset/set must reach IPC even if the cached value is unchanged:
        # another client may have changed the actual color transform.
        if target != current or action in ("reset", "set"):
            apply(target)
            persist_temperature(directory, target)
        return target


def start_daemon(directory):
    value = read_temperature(directory)
    if value == MAX_TEMP:
        command = ["hyprsunset", "--identity"]
    else:
        command = ["hyprsunset", "--temperature", str(value)]
    os.execvp(command[0], command)


def accepts_scroll(previous, control, direction, now):
    if not isinstance(previous, dict):
        return True
    try:
        elapsed = now - float(previous["at"])
        since_applied = now - float(previous["applied_at"])
        last_control = previous["control"]
        last_direction = previous["direction"]
    except (KeyError, ValueError, TypeError):
        return True
    if elapsed < 0 or since_applied < 0:
        return True
    if last_control != control:
        return elapsed >= GESTURE_SECONDS
    # Damp very fast reversals caused by a touchpad's smooth-scroll jitter.
    if last_direction != direction:
        return since_applied >= REPEAT_SECONDS * 2
    return since_applied >= REPEAT_SECONDS


def write_gesture(gate, record):
    gate.seek(0)
    gate.truncate()
    json.dump(record, gate)
    gate.flush()


def scroll(runtime, directory, control, direction):
    runtime.mkdir(parents=True, exist_ok=True)
    with (runtime / "gesture.lock").open("a+") as gate:
        try:
            fcntl.flock(gate, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            # Drop overlapping scroll events rather than queueing operations.
            return
        gate.seek(0)
        try:
            previous = json.load(gate)
        except (ValueError, OSError):
            previous = None
        now = time.monotonic()
        if not accepts_scroll(previous, control, direction, now):
            # Extend gesture ownership until input actually goes quiet, but
            # preserve the last applied timestamp for rate-limiting.
            previous["at"] = now
            write_gesture(gate, previous)
            return

        if control == "brightness":
            step = "1%+" if direction == "up" else "1%-"
            subprocess.run(
                ["brightnessctl", "-c", "backlight", "-n1", "set", step],
                check=True, stdout=subprocess.DEVNULL, timeout=2.0,
            )
        elif control == "temperature":
            action = "cooler" if direction == "up" else "warmer"
            change_temperature(directory, action)
        else:
            raise ValueError(f"invalid scroll control: {control}")

        applied = time.monotonic()
        write_gesture(gate, {"control": control, "direction": direction,
                             "at": applied, "applied_at": applied})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)

    temp = commands.add_parser("temperature")
    temp.add_argument("action", nargs="?", default="get",
                      choices=("get", "warmer", "cooler", "reset", "set", "run"))
    temp.add_argument("kelvin", nargs="?", type=int)
    wheel = commands.add_parser("scroll")
    wheel.add_argument("control", choices=("brightness", "temperature"))
    wheel.add_argument("direction", choices=("up", "down"))
    args = parser.parse_args()
    directory = state_directory()

    try:
        if args.command == "temperature":
            if args.action == "set" and args.kelvin is None:
                parser.error("temperature set requires kelvin")
            if args.action != "set" and args.kelvin is not None:
                parser.error("kelvin is accepted only by temperature set")
            if args.action == "get":
                print(read_temperature(directory))
            elif args.action == "run":
                start_daemon(directory)
            else:
                change_temperature(directory, args.action, args.kelvin)
        else:
            root = os.environ.get("XDG_RUNTIME_DIR")
            if not root:
                raise RuntimeError("XDG_RUNTIME_DIR is required for scroll isolation")
            scroll(Path(root) / "waybar-display", directory,
                   args.control, args.direction)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        print(f"desktop-display: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
