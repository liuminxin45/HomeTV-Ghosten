import json
import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

import activate_release as release


class Activation(unittest.TestCase):
    def setUp(self):
        self.state = dict(
            build=release.BUILD,
            id=8,
            digest="a",
            helper="b",
            grant="g",
            manifest="m",
            phase="waiting",
        )
        self.row = dict(id=8, digest="a", helper="b", status="done", reason="verified")

    def test_both_hashes_and_confirmed_status_required(self):
        self.assertTrue(release.verified(self.state, self.row))
        for change in (
            dict(status="waiting"),
            dict(reason="other-app"),
            dict(helper="c"),
            dict(id=9),
            dict(digest="f"),
        ):
            self.assertFalse(release.verified(self.state, {**self.row, **change}))

    def test_no_process_change_before_tv_or_changed_grant(self):
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(release, "PRIVATE", Path(tmp) / "state"),
            patch.object(release, "lookup", return_value=self.row),
            patch.object(release, "status", side_effect=AssertionError),
        ):
            release.store(self.state)
            self.row["status"] = "waiting"
            self.assertEqual(release.activate(), "waiting-tv")
            self.row["status"] = "done"
            with patch.object(release, "current", return_value="revoked"):
                self.assertEqual(release.activate(), "changed")

    def test_active_and_busy_are_idempotent(self):
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(release, "PRIVATE", Path(tmp) / "state"),
            patch.object(release, "lookup", return_value=self.row),
            patch.object(release, "manifest", return_value="m"),
            patch.object(release, "current", return_value="g"),
            patch.object(release, "local_call", side_effect=AssertionError),
        ):
            release.store(self.state)
            with patch.object(release, "status", return_value=dict(queuedWrites=1,youtube399=True,durable36=True,movies35=True)):
                self.assertEqual(release.activate(), "busy")
            with patch.object(release, "status", return_value=dict(remaining=0)):
                self.assertEqual(release.activate(), "busy")
            with patch.object(
                release, "status", return_value=dict(video316=True,weekly312=True,voiceSave3117=True,media311=True,youtube399=True,durable36=True, movies35=True)
            ):
                self.assertEqual(release.activate(), "active")
            self.assertEqual(
                json.loads(release.PRIVATE.read_bytes())["phase"], "active"
            )
            self.assertEqual(release.activate(), "active")
