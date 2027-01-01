#!/usr/bin/env python3
"""Temporary public read-only Google Drive links using rclone credentials."""

import argparse
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from urllib.parse import quote, urlencode
from urllib.request import Request, urlopen

REMOTE = "gdrive"
MOUNT = Path.home() / "GoogleDrive"
CONFIG = Path.home() / ".config/rclone/rclone.conf"
STATE = Path(os.environ.get("XDG_STATE_HOME", str(Path.home() / ".local/state"))) / "gshare"
API = "https://www.googleapis.com/drive/v3"


def rclone(*args):
    return subprocess.check_output(
        ["rclone", "--config", str(CONFIG), *args], text=True, timeout=90
    )


def access_token():
    # An authenticated operation refreshes the token in rclone's writable config.
    rclone("about", REMOTE + ":", "--json")
    token = json.loads(rclone("config", "dump"))[REMOTE]["token"]
    if isinstance(token, str):
        token = json.loads(token)
    return token["access_token"]


def api(token, method, path, body=None, **params):
    params["supportsAllDrives"] = "true"
    request = Request(
        API + path + "?" + urlencode(params),
        method=method,
        headers={
            "Authorization": "Bearer " + token,
            "Content-Type": "application/json",
        },
        data=json.dumps(body).encode() if body is not None else None,
    )
    with urlopen(request, timeout=30) as response:
        payload = response.read()
        return json.loads(payload) if payload else None


def duration(value):
    match = re.fullmatch(r"([1-9]\d*)([smhdw]?)", value)
    if not match:
        raise argparse.ArgumentTypeError("Use durations such as 30m, 1h, 2d or 1w")
    return int(match[1]) * {
        "": 1, "s": 1, "m": 60, "h": 3600, "d": 86400, "w": 604800
    }[match[2]]


def save(path, data):
    temporary = path.with_suffix(".tmp")
    with temporary.open("w") as stream:
        json.dump(data, stream)
        stream.flush()
        os.fsync(stream.fileno())
    temporary.replace(path)
    directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)


def file_endpoint(file_id):
    return "/files/" + quote(file_id, safe="")


def public_permissions(token, file_id):
    result = []
    params = {
        "fields": "nextPageToken,permissions(id,type,role,allowFileDiscovery)",
        "pageSize": 100,
    }
    while True:
        response = api(token, "GET", file_endpoint(file_id) + "/permissions", **params)
        result.extend(p for p in response.get("permissions", []) if p["type"] == "anyone")
        if not response.get("nextPageToken"):
            return result
        params["pageToken"] = response["nextPageToken"]


def local_to_remote(path):
    if not MOUNT.is_mount():
        raise RuntimeError(f"Google Drive is not mounted at {MOUNT}")
    root = MOUNT.resolve()
    local = Path(path).expanduser().resolve(strict=True)
    try:
        relative = local.relative_to(root)
    except ValueError as exc:
        raise RuntimeError(f"Path must be inside {MOUNT}") from exc
    if relative == Path("."):
        raise RuntimeError("Refusing to share the entire Drive")
    return local, REMOTE + ":" + relative.as_posix()


def record_path(file_id):
    return STATE / (hashlib.sha256(file_id.encode()).hexdigest() + ".json")


def share(path, timeout):
    local, remote_path = local_to_remote(path)
    metadata = json.loads(rclone("lsjson", "--stat", remote_path))
    file_id = metadata.get("ID")
    if not file_id:
        raise RuntimeError("rclone did not return a Google Drive file ID")
    if metadata.get("OrigID") and metadata["OrigID"] != file_id:
        raise RuntimeError("Refusing to share a shortcut target")
    token = access_token()
    endpoint = file_endpoint(file_id)
    record = record_path(file_id)
    if record.exists():
        raise RuntimeError("This item already has a managed share")
    if public_permissions(token, file_id):
        raise RuntimeError("Item is already publicly shared; existing permissions are unchanged")

    expires = time.time() + timeout
    expiry = datetime.datetime.fromtimestamp(expires).astimezone()
    entry = {
        "file_id": file_id, "path": str(local),
        "permission_id": None, "expires": expires,
    }
    # Record the cleanup intent durably before any public access is granted.
    save(record, entry)
    try:
        permission = api(
            token, "POST", endpoint + "/permissions",
            body={"type": "anyone", "role": "reader", "allowFileDiscovery": False},
            fields="id",
        )
        entry["permission_id"] = permission["id"]
        save(record, entry)
        metadata = api(token, "GET", endpoint, fields="id,webViewLink,resourceKey")
        link = metadata.get("webViewLink")
        if not link:
            params = {"id": file_id}
            if metadata.get("resourceKey"):
                params["resourcekey"] = metadata["resourceKey"]
            link = "https://drive.google.com/open?" + urlencode(params)
    except Exception:
        # A transport failure may have happened after the permission was created.
        # Keep the intent and request cleanup on the next timer tick.
        entry["expires"] = time.time()
        save(record, entry)
        raise

    print(f"Public read-only access until {expiry.isoformat()}", file=sys.stderr)
    print(link)


def revoke(token, entry):
    file_id = entry["file_id"]
    permissions = public_permissions(token, file_id)
    permission_id = entry["permission_id"]
    if permission_id is None:
        # Recovery after interruption before the response ID was persisted.
        # We only create reader / non-discoverable permissions, and refused an
        # existing public permission before writing the intent.
        if len(permissions) > 1 or any(
            p["role"] != "reader" or p.get("allowFileDiscovery")
            for p in permissions
        ):
            raise RuntimeError("Unexpected public ACL; inspect manually")
        permission_id = permissions[0]["id"] if permissions else None
    if permission_id is not None and any(p["id"] == permission_id for p in permissions):
        api(token, "DELETE", file_endpoint(file_id) + "/permissions/" + quote(permission_id, safe=""))
    if public_permissions(token, file_id):
        raise RuntimeError("Public permissions remain; inspect manually")


def reap():
    expired = []
    failures = 0
    for record in STATE.glob("*.json"):
        try:
            entry = json.loads(record.read_text())
            if entry["expires"] <= time.time():
                expired.append((record, entry))
        except (OSError, ValueError, KeyError) as error:
            print(f"Invalid share record {record}: {error}", file=sys.stderr)
            failures += 1
    if expired:
        token = access_token()
        for record, entry in expired:
            try:
                revoke(token, entry)
                record.unlink()
                print(f"Revoked: {entry['path']}", file=sys.stderr)
            except Exception as error:
                failures += 1
                print(f"Revocation failed: {entry['path']}: {error}", file=sys.stderr)
    return 1 if failures else 0


def main():
    parser = argparse.ArgumentParser(
        prog="gshare", description="Create temporary public Google Drive links"
    )
    parser.add_argument("path", nargs="?")
    parser.add_argument(
        "-t", "--timeout", "--expire", type=duration, default=3600,
        help="Public access duration (default: 1h)",
    )
    parser.add_argument("--reap", action="store_true", help="Revoke expired public links")
    args = parser.parse_args()
    if args.reap == bool(args.path):
        parser.error("Provide either a local path or --reap")

    os.umask(0o077)
    STATE.mkdir(parents=True, exist_ok=True)
    with (STATE / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if args.reap:
            return reap()
        share(args.path, args.timeout)
        return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:
        print(f"gshare: {error}", file=sys.stderr)
        sys.exit(1)
