"""Synthetic usage only. No accounts, real CLI, tokens or writes outside tempdir."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stdout
from datetime import date, datetime, timedelta
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

import codex_usage as meter
import daily
import provider


TODAY = date.today()
YESTERDAY = TODAY - timedelta(days=1)
USAGE = dict(
    input_tokens=107,
    cached_input_tokens=90,
    cache_write_input_tokens=3,
    output_tokens=15,
    reasoning_output_tokens=4,
)
SENSITIVE = "Private-text-not-for-logging"
TURN = json.dumps(dict(type="turn.completed", usage=USAGE)).encode()
RAW = b"\n".join(
    (
        b"junk",
        json.dumps(
            dict(type="item.completed", text=SENSITIVE, content=TURN.decode())
        ).encode(),
        TURN,
        b"truncated",
    )
)


def event(day, factor=1):
    at = datetime.combine(day, datetime.min.time()).astimezone().isoformat()
    usage = {k: v * factor for k, v in USAGE.items()}
    return (
        json.dumps(
            dict(
                timestamp=at,
                type="event_msg",
                payload=dict(type="token_count", info=dict(total_token_usage=usage)),
            )
        ).encode()
        + b"\n"
    )


class UsageTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.db = self.root / "GhostenTV/living-agent-v1"
        self.db.mkdir(parents=True)
        self.enterContext(patch.object(provider, "DEFAULT_ROOT", self.db))
        self.enterContext(patch.object(daily, "DEFAULT_ROOT", self.db))

    def tv(self, **kwargs):
        return meter.tv_report(self.db, YESTERDAY, TODAY, **kwargs)

    def test_record_no_secrets_or_nested_events(self):
        self.assertFalse(meter.record(self.db, SENSITIVE, "failed", RAW))
        self.assertFalse(meter.record(self.db, "voice", SENSITIVE, RAW))
        self.assertFalse(meter.record(self.db / "missing", "voice", "failed", RAW))
        self.assertTrue(meter.record(self.db, "voice", "completed", RAW))
        self.assertNotIn(SENSITIVE.encode(), (self.db / meter.DB).read_bytes())
        self.assertEqual(self.tv()["by_task"]["voice"]["total_tokens"], 122)
        self.assertEqual(self.tv()["cached_input_tokens"], 90)
        self.assertEqual(self.tv()["reasoning_output_tokens"], 4)
        self.assertEqual(self.tv()["turns"], 1)
        self.assertEqual(self.tv()["calls"], 1)

    def test_missing_is_separate_from_zero(self):
        fake = json.dumps(
            dict(
                type="item.completed", content=dict(type="turn.completed", usage=USAGE)
            )
        ).encode()
        for value in (
            None,
            fake,
            b'{"type":"turn.completed","usage":null}',
            b"bad",
            TURN.replace(b"107", b"-1"),
            TURN.replace(b"107", b"true"),
        ):
            meter.record(self.db, "identify", "cancelled", value)
        meter.record(
            self.db,
            "identify",
            "completed",
            b'{"type":"turn.completed","usage":{"input_tokens":0,"output_tokens":0}}',
        )
        self.assertEqual(self.tv()["total_tokens"], 0)
        self.assertEqual(self.tv()["cancelled"], 6)
        self.assertEqual(self.tv()["calls"], 7)
        self.assertEqual(self.tv()["unreported"], 6)

    def test_concurrent_increment_without_duplication(self):
        with ThreadPoolExecutor(max_workers=4) as workers:
            writes = [
                workers.submit(meter.record, self.db, "voice", "completed", RAW)
                for _ in range(20)
            ]
            self.assertTrue(all(w.result() for w in writes))
        meter.record(self.db, "catalog", "failed", RAW)
        self.assertEqual(self.tv()["calls"], 21)
        self.assertEqual(self.tv(task="voice")["total_tokens"], 20 * 122)
        self.assertEqual(self.tv(daily=True)["by_day"][TODAY.isoformat()]["failed"], 1)
        self.assertEqual(meter.tv_report(self.db, YESTERDAY, YESTERDAY)["calls"], 0)

    def test_provider_counts_success_error_and_timeout(self):
        with patch.object(provider.subprocess, "Popen") as start:
            proc = start.return_value
            proc.communicate.return_value = RAW, None
            proc.returncode = 0
            cancel = threading.Event()
            self.assertEqual(
                provider.execute([], ".", b"", cancel, 10, task="voice"), RAW
            )
            proc.returncode = 1
            with self.assertRaises(ValueError):
                provider.execute([], ".", b"", cancel, 10)
            proc.poll.return_value = None
            proc.communicate.return_value = b"", None
            with (
                patch.object(provider.psutil, "Process"),
                self.assertRaises(TimeoutError),
            ):
                provider.execute([], ".", b"", cancel, 0)
            cancel.set()
            with self.assertRaises(TimeoutError):
                provider.execute([], ".", b"", cancel, 10)
        self.assertEqual(self.tv()["calls"], 3)
        self.assertEqual(self.tv()["total_tokens"], 244)
        self.assertEqual(self.tv(task="voice")["completed"], 1)
        self.assertEqual(self.tv(task="identify")["failed"], 1)
        self.assertEqual(self.tv()["timeout"], 1)
        self.assertEqual(self.tv()["unreported"], 1)

    def test_follow_metered_even_if_output_rejected(self):
        cli = Mock(args=['web_search="disabled"', "--output-schema", "schema"])
        with (
            patch.object(daily, "Codex", return_value=cli),
            patch.object(daily.subprocess, "run") as run,
        ):
            run.return_value.stdout = RAW
            with (
                patch.object(daily, "candidates", side_effect=ValueError),
                self.assertRaises(ValueError),
            ):
                daily.discover([])
            run.side_effect = subprocess.TimeoutExpired(["codex"], 1)
            with self.assertRaises(subprocess.TimeoutExpired):
                daily.discover([])
        self.assertEqual(self.tv(task="follow")["calls"], 2)
        self.assertEqual(self.tv(task="follow")["total_tokens"], 122)
        self.assertEqual(self.tv()["unreported"], 1)

    def test_split_records_large_attachments_resets_and_midnight(self):
        path = (
            self.root
            / "sessions"
            / "rollout-11111111-2222-3333-4444-555555555555.jsonl"
        )
        path.parent.mkdir()
        # Deliberately straddle a block boundary in a valid usage record.
        at_edge = event(TODAY, 3)
        rest = event(TODAY) + event(TODAY, 2)
        pad = 256 * 1024 - len(rest) - len(at_edge) // 2
        path.write_bytes(
            event(YESTERDAY, 2)
            + b"z" * 600000
            + b"\n"
            + event(TODAY, 2)
            + at_edge
            + b"x" * (pad - 1)
            + b"\n"
            + rest
        )
        report = meter.session_report(self.root, date.min, TODAY, daily=True)
        self.assertEqual(report["total_tokens"], 5 * 122)
        self.assertEqual(report["counter_resets"], 1)
        self.assertEqual(report["by_day"][TODAY.isoformat()]["total_tokens"], 3 * 122)
        self.assertEqual(
            meter.session_report(self.root, YESTERDAY, YESTERDAY)["total_tokens"],
            2 * 122,
        )
        self.assertEqual(
            meter.session_report(self.root, TODAY, TODAY)["total_tokens"], 3 * 122
        )

    def test_optional_session_queries_count_deltas_only(self):
        thread = "11111111-2222-3333-4444-555555555555"
        data = event(YESTERDAY) + event(TODAY) + event(TODAY, 2) * 2 + event(TODAY, 3)
        for folder in ("sessions", "archived_sessions"):
            path = self.root / folder / f"rollout-local-{thread}.jsonl"
            path.parent.mkdir()
            path.write_bytes(data + b'{"type":"token_count"')
        now = meter.session_report(self.root, TODAY, TODAY)
        self.assertEqual(now["sessions_with_usage"], 1)
        self.assertEqual(now["total_tokens"], 244)
        self.assertEqual(now["invalid_events"], 1)
        self.assertEqual(
            meter.session_report(self.root, date.min, TODAY)["total_tokens"], 366
        )
        self.assertEqual(
            meter.session_report(self.root, date.min, TODAY, "other")["total_tokens"], 0
        )
        self.assertTrue(meter.record(self.db, "voice", "completed", RAW))
        with patch.dict(
            os.environ,
            LOCALAPPDATA=str(self.root),
            CODEX_HOME=str(self.root),
            CODEX_THREAD_ID=thread,
        ):
            for scope, expected in (
                ("machine", 366),
                ("sessions", 244),
                ("current", 244),
                ("tv", 122),
            ):
                argv = ["usage", "--scope", scope, "--period", "today", "--daily"]
                out = io.StringIO()
                with patch("sys.argv", argv), redirect_stdout(out):
                    meter.main()
                self.assertEqual(
                    json.loads(out.getvalue())["known_total_tokens"], expected
                )
                self.assertNotIn(thread, out.getvalue())
