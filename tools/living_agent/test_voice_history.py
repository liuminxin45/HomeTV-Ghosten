"""Only synthetic input, isolated pairing config and temporary encrypted volumes."""

import io
import json
import os
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch

from pairing import save
import voice_history as vh


class HistoryTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.addCleanup(vh.stop_history)
        self.config = dict(
            grantRef="private-pair", identify=True, titles=True, metadata=True
        )
        save(self.root, self.config)
        if os.name != "nt":
            # Test the storage protocol on non-Windows CI without a live DPAPI.
            from cryptography.fernet import Fernet

            cipher = Fernet(Fernet.generate_key())
            self.enterContext(
                patch.object(
                    vh,
                    "_dpapi",
                    lambda raw, on: (cipher.encrypt if on else cipher.decrypt)(raw),
                )
            )
        self.folder = self.root / vh._DIR
        self.records = self.folder / "records"

    def begin(self):
        self.assertTrue(vh.configure(self.root, "enable"))
        vh.start_history(self.root)
        return vh.VoiceHistory(self.root, "qwen")

    def finish(self, history):
        history.close()
        vh.stop_history()
        return vh.recent(self.root)["events"]

    def test_private_opt_in_and_cli(self):
        vh.start_history(self.root)
        history = vh.VoiceHistory(self.root, "qwen")
        history.event(1, dict(type="final", text="不能存"))
        self.assertEqual(self.finish(history), [])
        self.assertFalse(self.folder.exists())
        history = self.begin()
        history.event(1, dict(type="final", text="帮我播《聪明镇》"))
        self.finish(history)
        for switch, enabled in (
            ("--clear", True),
            ("--disable", False),
            ("--enable", True),
        ):
            with (
                patch("sys.argv", ["voice_history.py", switch]),
                patch("sys.stdout", new_callable=io.StringIO) as out,
            ):
                vh.main(self.root)
                self.assertIs(json.loads(out.getvalue())["enabled"], enabled)
            self.assertEqual(vh.recent(self.root)["events"], [])

    def test_cumulative_reply_multiple_receipts_and_turns(self):
        history = self.begin()
        history.event(1, dict(type="audio", pcm=b"\x00\x01", text="ambient"))
        history.event(1, dict(type="partial", text="半句"))
        history.event(1, dict(type="final", text="帮我播《聪明镇》"))
        history.tool(
            1,
            "play",
            {
                "title": "聪明镇",
                "index": 0,
                "season": 0,
                "episode": 0,
                "url": "ambient",
            },
            {"status": "denied", "answer": "ambient"},
            reason="validation",
            ms=12,
        )
        history.tool(1, "local_play", {}, {"status": "pending"}, reason="searching")
        history.tool(
            1, "local_play", {}, {"status": "ok", "count": 1}, reason="selected"
        )
        history.event(1, dict(type="reply", text="请看"))
        history.event(1, dict(type="reply", text="请看屏幕"))
        history.event(1, dict(type="done"))
        history.event(2, dict(type="final", text="搜现在就出发"))
        history.event(2, dict(type="reply", text="马上"))
        history.event(2, dict(type="interrupt"))
        history.event(3, dict(type="final", text="推荐一部剧"))
        history.event(3, dict(type="reply", text="给你推荐"))
        rows = self.finish(history)
        self.assertEqual(
            [r["kind"] for r in rows],
            [
                "final",
                "tool",
                "tool",
                "tool",
                "cloud_reply",
                "final",
                "cloud_reply",
                "interrupt",
                "final",
                "cloud_reply",
            ],
        )
        self.assertEqual(rows[0]["text"], "帮我播《聪明镇》")
        self.assertEqual(
            rows[1]["args"], dict(title="聪明镇", index=0, season=0, episode=0)
        )
        self.assertEqual(rows[1]["reason"], "validation")
        self.assertEqual(rows[1]["ms"], 12)
        self.assertEqual(rows[2]["status"], "pending")
        self.assertEqual(rows[3]["count"], 1)
        self.assertEqual(rows[4]["text"], "请看屏幕")
        self.assertEqual(rows[-1]["turn"], 3)
        self.assertEqual(
            vh.recent(self.root, session=history.session, limit=2)["events"], rows[-2:]
        )
        self.assertFalse(vh.recent(self.root, session="different")["events"])
        self.assertNotIn("ambient", repr(rows))
        self.assertNotIn("半句", repr(rows))
        raw = b"".join(p.read_bytes() for p in self.folder.rglob("*") if p.is_file())
        for value in ("private-pair", "聪明镇", "请看屏幕", "qwen", "ambient"):
            self.assertNotIn(value.encode(), raw)

    def test_never_persist_known_private_fields_or_malformed_tool(self):
        history = self.begin()
        for text in (
            "sK-abc",
            "给我看 ＡＰＩ ＫＥＹ abc",
            "https://invalid.test/t",
            "name@mail.com",
            "192.168.0.3",
            "c:\\private\\directory",
            "我的密码是456",
            "手机号123-4567-0000",
            "token=private",
            "a" * 2500,
            "文件在/volume1/",
        ):
            history.event(1, dict(type="final", text=text))
        history.tool(
            1,
            "play",
            dict(title="Bearer secret", episode=True, season=-1, index=2**100),
            {"status": "ok"},
        )
        history.tool(
            1,
            ["ambient"],
            dict(title="ambient"),
            dict(status=["ambient"], count=False),
            reason="ambient",
        )
        rows = self.finish(history)
        self.assertTrue(rows)
        self.assertTrue(all(r["text"] == vh._redacted for r in rows[:-2]))
        self.assertEqual(rows[-2]["args"], dict(title=vh._redacted))
        self.assertEqual(rows[-1]["name"], "unknown")
        self.assertEqual(rows[-1]["reason"], "other")
        self.assertNotIn("ambient", repr(rows))

    def test_revoke_repair_and_clear_during_session(self):
        history = self.begin()
        history.event(1, dict(type="reply", text="清除前"))
        vh.configure(self.root, "clear")
        self.assertEqual(self.finish(history), [])
        history = self.begin()
        history.event(1, dict(type="final", text="配对前"))
        self.assertTrue(self.finish(history))
        save(self.root, dict(self.config, grantRef="new"))
        self.assertFalse(vh.recent(self.root)["enabled"])
        history = self.begin()
        self.assertFalse(self.finish(history))
        history = self.begin()
        history.event(1, dict(type="final", text="不能再保存"))
        save(self.root, dict(self.config, grantRef="new", titles=False))
        self.assertFalse(self.finish(history))
        vh.clear_history(self.root)
        self.assertFalse((self.folder / vh._PERMISSION).exists())

    def test_rotate_expire_preserve_foreign_files_and_skip_torn_tail(self):
        history = self.begin()
        vh._writer.files.limit = 1400
        for turn in range(32):
            history.event(turn + 1, dict(type="final", text="播聪明镇" * 10))
        self.assertTrue(self.finish(history))
        files = list(vh._owned(self.records))
        self.assertEqual(len(files), 8)
        self.assertTrue(all(p.stat().st_size <= 1400 for p in files))
        with files[-1].open("ab") as out:
            out.write(b"truncated")
        self.assertEqual(vh.recent(self.root)["unreadable"], 1)
        old = self.records / "trial-20000101-000000.jsonl"
        old.write_bytes(b"old")
        other = self.records / "keep.ini"
        other.write_bytes(b"keep")
        link = self.records / "trial-20000101-000001.jsonl"
        os.link(other, link)
        history = self.begin()
        history.event(33, dict(type="final", text="续播"))
        self.assertEqual(self.finish(history)[-1]["turn"], 33)
        self.assertFalse(old.exists())
        vh.clear_history(self.root)
        self.assertTrue(link.is_file())
        self.assertEqual(other.read_bytes(), b"keep")

    def test_idle_cleanup_queue_bounds_and_dpapi_unavailable(self):
        history = self.begin()
        self.finish(history)
        vh.recent(self.root)
        old = self.records / "trial-20000101-000000.jsonl"
        writer = vh._Writer(self.root, sweep=0.05, size=2)
        try:
            time.sleep(0.1)
            old.write_bytes(b"old")
            for _ in range(100):
                if not old.exists():
                    break
                time.sleep(0.01)
            self.assertFalse(old.exists())
            with patch.object(vh, "_dpapi", side_effect=OSError("fail closed")):
                for _ in range(500):
                    writer.push(time.time_ns(), {"text": "no plaintext"})
                self.assertLessEqual(writer.queue.qsize(), 2)
                writer.stop()
        finally:
            writer.stop()
        self.assertFalse(list(vh._owned(self.records)))

    def test_receipts_error_enums_and_known_drops(self):
        history = self.begin()
        history.event(0, {"type": "error", "code": "qwen-budget"})
        history.event(0, {"type": "error", "code": "qwen-credential-private"})
        expected = ("tv", "interrupt", "control", "suggestion", "rejected")
        for reason in expected:
            history.tool(1, "local_search", {}, {"status": "ambiguous"}, reason=reason)
        with patch.object(vh._writer.queue, "put_nowait", side_effect=vh.queue.Full):
            history.event(2, {"type": "final", "text": "drop me"})
        history.event(3, {"type": "final", "text": "继续"})
        rows = self.finish(history)
        self.assertEqual(
            [r["reason"] for r in rows if r["kind"] == "tool"], list(expected)
        )
        self.assertEqual(
            [r["reason"] for r in rows if r["kind"] == "error"],
            ["qwen-budget", "other"],
        )
        self.assertEqual([r["count"] for r in rows if r["kind"] == "dropped"], [1])
        self.assertNotIn("drop me", repr(rows))
