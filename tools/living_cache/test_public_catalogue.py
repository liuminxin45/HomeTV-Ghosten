import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "living_agent"))
try:
    from catalogue_mirror import public, publish
finally:
    sys.path.pop(0)


class MirrorTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.folder = self.base / "nas"
        self.folder.mkdir()
        self.source = self.base / "explore34.json"
        self.doc = {
            "v": 1,
            "day": "2025-11-30",
            "items": [
                dict(
                    id=f"cn.1.{i}",
                    title="公开样片",
                    kind="film",
                    year=2021,
                    poster="https://image.tmdb.org/t/p/w500/public.jpg",
                )
                for i in range(8)
            ],
        }
        self.write()

    def write(self):
        self.source.write_text(json.dumps(self.doc), encoding="utf-8")

    def test_invalid_fields_and_urls(self):
        for field, value in [
            ("url", "private"),
            ("cookie", "token"),
            ("poster", "https://localhost/path"),
            ("title", "http://host"),
            ("id", "private.123"),
            ("cast", [{"path": "private"}]),
        ]:
            with self.assertRaises((ValueError, TypeError)):
                public.validate(
                    json.dumps(
                        dict(
                            self.doc,
                            items=[dict(self.doc["items"][0], **{field: value})],
                        )
                    ).encode()
                )

    def test_last_good_generation_survives_broken_publish(self):
        self.assertTrue(publish(self.base, self.folder))
        self.assertFalse(publish(self.base, self.folder))
        self.doc["day"] = "2025-12-01"
        self.write()
        with patch.object(os, "replace", side_effect=OSError):
            with self.assertRaises(OSError):
                publish(self.base, self.folder)
        self.assertEqual(public.latest(self.folder)[0]["day"], "2025-11-30")
        self.assertTrue(publish(self.base, self.folder))
        (self.folder / "current.json").write_bytes(b"bad")
        self.assertEqual(public.latest(self.folder)[0]["day"], "2025-11-30")
        self.assertTrue(publish(self.base, self.folder))
        self.doc["day"] = "2025-10-01"
        self.write()
        self.assertFalse(publish(self.base, self.folder))

    def test_role_scope_and_disabled(self):
        self.assertFalse(publish(self.base, self.folder, lambda: False))
        self.assertNotEqual(public.capability("a" * 64), "a" * 64)
        self.assertNotEqual(public.capability("a" * 64), public.capability("b" * 64))
