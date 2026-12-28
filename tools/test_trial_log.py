"""Isolated v1 recorder regression. No personal configuration or TV required."""

import ast
from email.message import Message
import http.client
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

if __package__:
    from . import trial_log as trial
else:
    import trial_log as trial


HERE = Path(__file__).resolve().parent
TODAY = 1781654400  # 2026-06-17 00:00 UTC


def rows(root):
    return [
        json.loads(line)
        for path in sorted(root.glob("trial-*.jsonl"))
        for line in path.read_text("utf8").splitlines()
    ]


class RecorderTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.logs = self.root / "trial"

    def test_strict_schema_no_free_text_or_unbounded_data(self):
        r = trial.Recorder("pc", self.logs)
        for kwargs in [
            dict(ms=-1),
            dict(ms=float("nan")),
            dict(ms=float("inf")),
            dict(ms=604800001),
            dict(metrics={"bytes": 10**13}),
            dict(metrics={"http": False}),
            dict(metrics={"bytes": "credential"}),
            dict(metrics={"credential": 12}),
        ]:
            self.assertFalse(r.record("agent", "request", **kwargs))
        self.assertFalse(r.record("credential", "request"))
        self.assertFalse(r.record("agent", "credential"))
        self.assertFalse(r.record("agent", "request", "credential"))
        self.assertTrue(
            r.record("agent", "request", trace="credential", metrics={"http": 200})
        )
        self.assertTrue(
            r.record("agent", "request", "warn", ms=1.8, trace="0123456789abcdef")
        )
        r.close()
        result = rows(self.logs)
        self.assertEqual(len(result), 2)
        self.assertNotIn("credential", json.dumps(result))
        self.assertEqual(result[0]["run"], result[1]["run"])
        self.assertEqual(result[0]["seq"], 1)
        self.assertEqual(result[1]["seq"], 2)
        self.assertEqual(result[1]["ms"], 2)
        self.assertEqual(result[1]["trace"], "0123456789abcdef")
        self.assertNotIn("trace", result[0])

    def test_rotation_and_idle_cleanup(self):
        now = [TODAY]
        r = trial.Recorder(
            "nas", self.logs, limit=400, clock=lambda: now[0], sweep=0.02
        )
        self.addCleanup(r.close)
        for _ in range(100):
            self.assertTrue(r.record("cache", "stream"))
        for _ in range(200):
            with trial._locked(self.logs):
                if (
                    len(list(self.logs.glob("*.jsonl"))) == 8
                    and r.seq == 100
                    and r.queue.empty()
                    and rows(self.logs)[-1]['seq']==100
                ):
                    break
            time.sleep(0.01)
        archives = list(self.logs.glob("*.jsonl"))
        self.assertEqual(len(archives), 8)
        self.assertLessEqual(max(p.stat().st_size for p in archives), 400)
        untouched = [
            self.logs / name
            for name in ["other.jsonl", "trial-01010230-000000.jsonl", "server.key"]
        ]
        for file in untouched:
            file.write_text("not a log", "utf8")
        now[0] += 7 * 86400
        for _ in range(160):
            if not any(file.exists() for file in archives):
                break
            time.sleep(0.02)
        self.assertFalse(any(file.exists() for file in archives))
        for file in untouched:
            self.assertEqual(file.read_text("utf8"), "not a log")

    def test_midnight_preserves_seven_dates_and_no_mixed_partial_line(self):
        for day in range(9):
            t = TODAY + 86400 * day
            r = trial.Recorder("pc", self.logs, clock=lambda: t)
            r.record("ai", "catalog")
            r.close()
        self.assertEqual(len(rows(self.logs)), 7)
        latest = sorted(self.logs.glob("*.jsonl"))[-1]
        with latest.open("ab") as f:
            f.write(b'{"v":1')
        r = trial.Recorder("pc", self.logs, clock=lambda: t)
        r.record("ai", "catalog")
        r.close()
        self.assertTrue(latest.read_bytes().endswith(b'{"v":1'))
        last = sorted(self.logs.glob("*.jsonl"))[-1]
        self.assertNotEqual(last, latest)
        self.assertEqual(json.loads(last.read_bytes())["v"], 1)

    def test_cross_process_lock_and_exit_flush(self):
        code = (
            "import sys;sys.path.insert(0,sys.argv[1]);import trial_log as t;"
            "t.start('release',sys.argv[2]);"
            "[t.record('release','manifest') for i in range(60)]"
        )
        env = {**os.environ, "LOCALAPPDATA": str(self.root)}
        processes = [
            subprocess.Popen(
                [sys.executable, "-I", "-B", "-c", code, str(HERE), str(self.logs)],
                env=env,
                stderr=subprocess.PIPE,
            )
            for _ in range(3)
        ]
        for p in processes:
            _, err = p.communicate(timeout=20)
            self.assertEqual((p.returncode, err), (0, b""))
        writes = rows(self.logs)
        self.assertEqual(len(writes), 3 * 62)
        self.assertEqual(len({(x["run"], x["seq"]) for x in writes}), len(writes))

    def test_blocked_writer_drops_without_blocking_business(self):
        hold = threading.Event()
        waiting = threading.Event()
        store = trial.Volumes.write

        def slow(obj, now, lines):
            if not hold.is_set():
                waiting.set()
                hold.wait(4)
            return store(obj, now, lines)

        with patch.object(trial.Volumes, "write", slow):
            r = trial.Recorder("pc", self.logs, size=2)
            self.assertTrue(waiting.wait(2))
            self.assertTrue(r.record("agent", "request"))
            self.assertTrue(r.record("agent", "request"))
            self.assertFalse(r.record("agent", "request"))
            hold.set()
            r.close()
        self.assertEqual(rows(self.logs)[-1]["metrics"], {"count": 1})

    def test_hardlinks_and_unknown_entries_are_never_removed(self):
        self.logs.mkdir()
        private = self.root / "private"
        private.write_text("private", "utf8")
        link = self.logs / "trial-20181231-000001.jsonl"
        try:
            os.link(private, link)
        except OSError:
            self.skipTest("hardlinks not supported")
        r = trial.Recorder("nas", self.logs)
        r.record("cache", "submit")
        r.close()
        self.assertTrue(link.exists())
        self.assertEqual(private.read_text("utf8"), "private")

    def test_trace_bounded_and_thread_isolated(self):
        m = Message()
        m.add_header("X-Trial-Trace", "abcdef0123456789")
        self.assertEqual(trial.header(m), "abcdef0123456789")
        with trial.bound(trial.header(m)):
            read = trial.capture(trial.current)
        self.assertIsNone(trial.current())
        self.assertEqual(read(), "abcdef0123456789")
        m.add_header("X-Trial-Trace", "deadbeefdeadbeef")
        self.assertIsNone(trial.header(m))
        with trial.bound("https://invalid"):
            self.assertIsNone(trial.current())

    def _script(self, path):
        spec = importlib.util.spec_from_file_location("fixture", path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    def test_isolated_dsm_helper_and_backward_compatibility(self):
        for relative in ("living_cache/nas_cache.py", "../companion/nas_feed.py"):
            src = HERE / relative
            script = self.root / src.name
            shutil.copy(src, script)
            helper = self.root / "trial_log.py"
            helper.unlink(missing_ok=True)
            standalone = self._script(script)
            standalone._start_trial(self.root)
            self.assertIsNone(standalone._trial)
            shutil.copy(HERE / "trial_log.py", helper)
            code = (
                "import runpy,sys;x=runpy.run_path(sys.argv[1]);f=x['_start_trial'];"
                "f(sys.argv[2]);assert f.__globals__['_trial'] is not None"
            )
            subprocess.run(
                [sys.executable, "-I", "-B", "-c", code, str(script), str(self.root)],
                check=True,
                timeout=12,
            )
            ast.parse(helper.read_text("utf8"), feature_version=(3, 8))
        self.assertEqual({r["source"] for r in rows(self.logs)}, {"nas", "release"})

    def test_release_feed_cannot_serve_trial_folder(self):
        feed = self._script(HERE.parent / "companion/nas_feed.py")
        feed._trial = trial
        trial.start("release", self.logs)
        with feed.Server(("127.0.0.1", 0), self.root) as server:
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                for url in (
                    "/trial/secret.jsonl",
                    "/trial_log.py",
                    "/latest.json?token=secret",
                ):
                    client = http.client.HTTPConnection(
                        *server.server_address, timeout=3
                    )
                    try:
                        client.request("GET", url)
                        response = client.getresponse()
                        self.assertEqual(response.status, 404)
                        self.assertEqual(response.read(), b"")
                    finally:
                        client.close()
            finally:
                server.shutdown()
                thread.join(2)
                trial.stop()
        events = rows(self.logs)
        self.assertNotIn("secret", json.dumps(events))
        self.assertEqual(sum(r["status"] == "error" for r in events), 3)


if __name__ == "__main__":
    unittest.main()
