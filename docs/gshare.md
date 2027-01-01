# Temporary Google Drive links

The Home Manager module `modules/home-google-drive.nix` installs `rclone`,
`gshare`, the existing Google Drive mount service and a persistent user timer.
It assumes a writable `~/.config/rclone/rclone.conf` with a fully authorized
Google Drive remote called `gdrive` (Drive API enabled, full Drive scope).

After rebuilding, verify:

```sh
systemctl --user status google-drive.service
systemctl --user list-timers gshare-cleanup.timer
findmnt ~/GoogleDrive
```

Examples:

```sh
gshare ~/GoogleDrive/report.pdf
gshare ~/GoogleDrive/report.pdf --timeout 30m
gshare ~/GoogleDrive/Folder -t 2h
gshare ~/GoogleDrive/report.pdf | wl-copy
gshare --reap
journalctl --user -u gshare-cleanup.service -f
```

Zsh completes local paths (including spaces) and duration arguments. URLs are
printed to stdout; diagnostic messages and expiry are printed to stderr.
Wait for rclone to upload newly created files before sharing them.

Google Drive does not natively expire anyone-with-link permissions, so the
utility grants read-only, non-discoverable access, stores the file and permission
IDs, and explicitly revokes access after expiry. Its records are private and
persist in `$XDG_STATE_HOME/gshare` (default `~/.local/state/gshare`).
It refuses to modify existing public permissions or share the mount root.

The timer runs every minute with persistent catch-up and retries. The NixOS
configuration enables lingering for mg so the service can run without a login.
**Expiration is not guaranteed while the computer is off, suspended, without
network access, or unable to authenticate.** Folder links may expose all
descendants; downloaded copies cannot be recalled. Do not modify the same
public ACL concurrently from another client. Test a non-sensitive file using
a private browser window before relying on the tool.

Do not commit OAuth credentials or runtime share records.

Unit tests (no Google credentials needed):

```sh
nix shell nixpkgs#python3 -c python3 -m unittest discover -s tests -p test_gshare.py
```
