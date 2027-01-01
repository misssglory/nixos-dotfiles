"""Offline unit tests for the Google Drive sharing lifecycle."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "gshare", Path(__file__).resolve().parents[1] / "scripts/gshare.py"
)
gshare = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gshare)


class SharingTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)
        self.permissions = []
        self.fail_delete = False
        self.fail_create = False
        self.file_id = "stable-file-id"
        self.patches = [
            patch.object(gshare, "STATE", self.state),
            patch.object(gshare, "local_to_remote", return_value=(Path("/drive/test file.pdf"), "gdrive:test file.pdf")),
            patch.object(gshare, "rclone", return_value=json.dumps({"ID": self.file_id})),
            patch.object(gshare, "access_token", return_value="fake-token"),
            patch.object(gshare, "api", side_effect=self.fake_api),
        ]
        for item in self.patches:
            item.start()
            self.addCleanup(item.stop)

    def fake_api(self, token, method, path, body=None, **params):
        if method == "GET" and path.endswith("/permissions"):
            return {"permissions": list(self.permissions)}
        if method == "POST":
            self.assertEqual(body, {
                "type": "anyone", "role": "reader", "allowFileDiscovery": False
            })
            self.permissions.append({"id": "public-id", **body})
            if self.fail_create:
                raise TimeoutError("response lost")
            return {"id": "public-id"}
        if method == "GET":
            return {"webViewLink": "https://drive.google.com/open?id=stable-file-id"}
        if method == "DELETE":
            if self.fail_delete:
                raise OSError("network down")
            self.permissions = [
                p for p in self.permissions if p["id"] != path.rsplit("/", 1)[-1]
            ]
            return None
        self.fail("unexpected API call")

    def create(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            gshare.share("/drive/test file.pdf", 3600)
        return out.getvalue().strip()

    def expire(self):
        record = gshare.record_path(self.file_id)
        entry = json.loads(record.read_text())
        entry["expires"] = 0
        gshare.save(record, entry)

    def test_duration(self):
        self.assertEqual(gshare.duration("1h"), 3600)
        self.assertEqual(gshare.duration("30m"), 1800)
        self.assertEqual(gshare.duration("2d"), 172800)
        for bad in ("0h", "-1h", "abc", "1.5h"):
            with self.assertRaises(Exception):
                gshare.duration(bad)

    def test_share_and_revoke_by_id(self):
        self.assertTrue(self.create().startswith("https://drive.google.com/"))
        record = gshare.record_path(self.file_id)
        self.assertEqual(json.loads(record.read_text())["permission_id"], "public-id")
        self.assertEqual(gshare.reap(), 0)
        self.assertTrue(self.permissions)
        self.expire()
        self.assertEqual(gshare.reap(), 0)
        self.assertFalse(self.permissions)
        self.assertFalse(record.exists())

    def test_existing_share_is_not_modified(self):
        self.permissions.append({"id": "old", "type": "anyone", "role": "reader"})
        with self.assertRaisesRegex(RuntimeError, "already publicly shared"):
            self.create()
        self.assertEqual(self.permissions[0]["id"], "old")
        self.assertFalse(gshare.record_path(self.file_id).exists())

    def test_retry_after_network_failure(self):
        self.create()
        self.expire()
        self.fail_delete = True
        self.assertEqual(gshare.reap(), 1)
        self.assertTrue(gshare.record_path(self.file_id).exists())
        self.fail_delete = False
        self.assertEqual(gshare.reap(), 0)
        self.assertFalse(self.permissions)

    def test_lost_create_response_is_recoverable(self):
        self.fail_create = True
        with self.assertRaises(TimeoutError):
            self.create()
        self.assertTrue(self.permissions)
        self.assertEqual(gshare.reap(), 0)
        self.assertFalse(self.permissions)

    def test_unexpected_acl_is_not_removed(self):
        self.fail_create = True
        with self.assertRaises(TimeoutError):
            self.create()
        self.permissions[0]["role"] = "writer"
        self.assertEqual(gshare.reap(), 1)
        self.assertTrue(self.permissions)


if __name__ == "__main__":
    unittest.main()
