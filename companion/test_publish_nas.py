"""Offline publisher tests using only a local temporary directory."""
import hashlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import call, patch
from zipfile import ZipFile

if __package__:
    from . import publish_nas as nas
else:
    import publish_nas as nas

serve = nas.serve


class PublisherTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.live = self.root / "lan-release.zip"
        self.backup = self.root / "lan-release.previous.zip"
        self.unrelated = self.root / "notes.txt"
        self.unrelated.write_bytes(b"untouched")
        self.codes = {serve.ASSISTANT: 20409, serve.GHOSTEN: 20407}
        self.apks = {pkg: pkg.encode() for pkg in self.codes}
        self.verify = self.enterContext(patch.object(serve, "verify", side_effect=self.fixture))

    def fixture(self, source, package):
        apk = self.apks[package]
        return dict(package=package, versionCode=self.codes[package], versionName="1.0.0",
                    size=len(apk), sha256=hashlib.sha256(apk).hexdigest()), apk

    def upgrade(self, package):
        self.codes[package] += 1
        self.apks[package] += b"+"
        nas.publish(self.root)

    def test_cli_requires_destination_and_verifies_default_or_custom_player(self):
        with patch("sys.argv", ["publish_nas.py"]), patch("sys.stderr", io.StringIO()):
            with self.assertRaises(SystemExit):
                nas.main()
        self.verify.assert_not_called()
        for extra, expected in (([], serve.PLAYER), (["--player", "other.apk"], Path("other.apk"))):
            args = ["publish_nas.py", "--destination", str(self.root), *extra]
            with patch("sys.argv", args), patch("sys.stdout", io.StringIO()):
                nas.main()
            self.assertEqual(self.verify.call_args_list, [
                call(serve.APK, serve.ASSISTANT), call(expected, serve.GHOSTEN)])
            self.verify.reset_mock()
        self.assertFalse(self.backup.exists())

    def test_missing_share_and_invalid_input_do_not_write(self):
        with self.assertRaises(NotADirectoryError):
            nas.publish(self.root / "missing")
        self.verify.side_effect = [self.fixture(None, serve.ASSISTANT), ValueError("wrong signer")]
        with self.assertRaisesRegex(ValueError, "wrong signer"):
            nas.publish(self.root)
        self.assertEqual(list(self.root.iterdir()), [self.unrelated])

    def test_four_routes_and_one_distinct_backup(self):
        self.apks[serve.GHOSTEN] = b"x" * (nas.nas_feed.CHUNK * 2 + 1)
        nas.publish(self.root)
        with ZipFile(self.live) as archive:
            self.assertEqual({"/" + name for name in archive.namelist()}, serve.ROUTES)
            for package, (manifest, payload) in serve.CHANNELS.items():
                info, apk = self.fixture(None, package)
                self.assertEqual(json.loads(archive.read(manifest)), info)
                self.assertEqual(archive.read(payload), apk)
        for package in self.codes:
            old = self.live.read_bytes()
            self.upgrade(package)
            latest = self.live.read_bytes()
            self.assertNotEqual(old, latest)
            nas.publish(self.root)
            self.assertEqual(self.live.read_bytes(), latest)
            self.assertEqual(self.backup.read_bytes(), old)
        self.assertEqual(set(self.root.iterdir()), {
            self.live, self.backup, self.live.with_suffix(".lock"), self.unrelated})
        self.assertEqual(self.unrelated.read_bytes(), b"untouched")

    def test_either_version_rollback_or_same_code_change_blocks_both(self):
        nas.publish(self.root)
        self.upgrade(serve.ASSISTANT)
        self.upgrade(serve.GHOSTEN)
        current, previous = self.live.read_bytes(), self.backup.read_bytes()
        for package in self.codes:
            other = next(pkg for pkg in self.codes if pkg != package)
            with patch.dict(self.codes, {other: self.codes[other] + 1}):
                with patch.dict(self.codes, {package: self.codes[package] - 1}):
                    with self.assertRaisesRegex(ValueError, "rollback"):
                        nas.publish(self.root)
                with patch.dict(self.apks, {package: b"changed"}):
                    with self.assertRaisesRegex(ValueError, "same versionCode"):
                        nas.publish(self.root)
            self.assertEqual(self.live.read_bytes(), current)
            self.assertEqual(self.backup.read_bytes(), previous)

    def test_bad_live_digest_is_not_trusted(self):
        nas.publish(self.root)
        with ZipFile(self.live) as archive:
            entries = {name: archive.read(name) for name in archive.namelist()}
        entries["player.apk"] = b"x" * len(entries["player.apk"])
        with ZipFile(self.live, "w") as archive:
            for name, contents in entries.items():
                archive.writestr(name, contents)
        corrupt = self.live.read_bytes()
        with self.assertRaisesRegex(ValueError, "digest"):
            self.upgrade(serve.GHOSTEN)
        self.assertEqual(self.live.read_bytes(), corrupt)
        self.assertFalse(self.backup.exists())

    def test_staging_and_rename_failures_preserve_current_and_backup(self):
        nas.publish(self.root)
        self.upgrade(serve.GHOSTEN)
        current, previous = self.live.read_bytes(), self.backup.read_bytes()
        replace = Path.replace

        def fail_backup(path, target):
            if target == self.backup:
                raise OSError("backup unavailable")
            return replace(path, target)

        for failure in (patch.object(ZipFile, "writestr", side_effect=OSError("full")),
                        patch.object(nas.shutil, "copyfile", side_effect=OSError("copy failed")),
                        patch.object(Path, "replace", side_effect=OSError("in use")),
                        patch.object(Path, "replace", new=fail_backup)):
            with failure, self.assertRaises(OSError):
                self.upgrade(serve.ASSISTANT)
            self.assertEqual(self.live.read_bytes(), current)
            self.assertEqual(self.backup.read_bytes(), previous)
            self.assertFalse(list(self.root.glob(".publish-*")))

    def test_failed_read_back_before_or_after_swap_preserves_live(self):
        nas.publish(self.root)
        original = self.live.read_bytes()
        read = nas.read_snapshot
        for failed_read in ("next.zip", "previous.zip", "lan-release.zip"):
            def mismatched(path):
                info = read(path)
                if path.name == failed_read and (path != self.live or path.read_bytes() != original):
                    return {}
                return info

            with patch.object(nas, "read_snapshot", mismatched), self.assertRaisesRegex(ValueError, "read-back"):
                self.upgrade(serve.ASSISTANT)
            self.assertEqual(self.live.read_bytes(), original)
            self.assertFalse(self.backup.exists())

    def test_exclusive_publication(self):
        with nas.publisher_lock(self.live):
            with self.assertRaises(OSError):
                nas.publish(self.root)
        self.assertFalse(self.live.exists())
        nas.publish(self.root)
        self.assertTrue(self.live.exists())


if __name__ == "__main__":
    unittest.main()
