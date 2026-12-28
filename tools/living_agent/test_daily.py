"""Offline follow planner tests. Synthetic TV snapshots and Codex JSONL only."""

from contextlib import chdir, redirect_stdout
import hashlib
import io
import json
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

from jsonschema import ValidationError

import daily
import follow_store as queue
from operations import Fault
from pairing import encode, save


GRANT = "test-grant"
URL = "https://pan.quark.cn/s/abc123DEF456"
SECOND = "https://pan.quark.cn/s/abc123DEF457"
THIRD = "https://pan.quark.cn/s/abc123DEF458"
PASSWORD = "Ab12"


def work(n=1, **changes):
    return {
        **dict(
            ref=f"w_{n:032x}",
            title=f"样片{n}",
            year=2026,
            season=2,
            episode=3,
            kind="follow",
        ),
        **changes,
    }


def result(*urls, index=0, status="found"):
    return dict(
        index=index,
        status=status,
        candidates=[dict(url=url, passcode=PASSWORD) for url in urls],
    )


def event(kind, **fields):
    return encode(dict(type="item.completed", item=dict(type=kind, **fields)))


def search(*urls):
    return event("web_search", results=[dict(url=url) for url in urls])


def reply(*rows):
    return event("agent_message", text=json.dumps(dict(results=list(rows))))


class ParserTests(unittest.TestCase):
    def test_rank_deduplicate_and_limit_each_gap(self):
        raw = b"\n".join(
            [
                event("tool_call", id="1", tool="exec"),
                event("reasoning"),
                search(URL, SECOND, THIRD),
                event("web_search", action=dict(type="open_page", url=URL)),
                reply(result(SECOND, SECOND, THIRD, URL, index=1), result(URL)),
            ]
        )
        matches = daily.candidates(raw, 2)
        self.assertEqual(
            [url for index, url, _ in matches if index == 1], [SECOND, THIRD]
        )
        self.assertCountEqual(
            matches, [(0, URL, PASSWORD), (1, SECOND, PASSWORD), (1, THIRD, PASSWORD)]
        )

    def test_unverified_and_unreleased_do_not_become_tasks(self):
        for state in ("no_match", "uncertain", "not_aired"):
            with self.subTest(state=state):
                raw = search(URL) + b"\n" + reply(result(URL, status=state))
                self.assertEqual(daily.candidates(raw, 1), [])

    def test_link_must_appear_in_search_evidence(self):
        for evidence in (
            search(SECOND),
            search(URL + "x"),
            event("web_search", action=dict(type="search", query=URL)),
            event("web_search", action=dict(type="search", queries=[URL])),
        ):
            with self.subTest(evidence=evidence):
                self.assertEqual(
                    daily.candidates(evidence + b"\n" + reply(result(URL)), 1), []
                )
        opened = event("web_search", action=dict(type="open_page", url=URL))
        self.assertEqual(
            daily.candidates(opened + b"\n" + reply(result(URL)), 1),
            [(0, URL, PASSWORD)],
        )

    def test_reject_lookalikes_and_bad_passcodes(self):
        bad = [
            URL.replace("https:", "http:"),
            URL.replace(".cn", ".cn.example"),
            URL.replace(".cn", ".cn@example.org"),
            URL + "?x=1",
            URL[:-1],
            URL + "/x",
        ]
        row = result(*bad)
        row["candidates"].extend(
            dict(url=URL, passcode=pwd)
            for pwd in ("x", "123456789", "abc!", "ＡＢＣＤ")
        )
        row["candidates"].append(dict(url=SECOND, passcode=""))
        self.assertEqual(
            daily.candidates(search(*bad, URL, SECOND) + b"\n" + reply(row), 1),
            [(0, SECOND, "")],
        )

    def test_missing_failed_or_disallowed_tool_events(self):
        valid = search(URL) + b"\n" + reply(result(URL))
        for raw in [
            reply(result(URL)),
            search(URL),
            b" " * 5_000_001,
            valid + b'\n{"type":"turn.failed"}',
            valid + b'\n{"type":"error"}',
            valid + b"\n" + event("tool_call", tool="exec", command="ignored"),
            *(
                valid + b"\n" + event(kind)
                for kind in ("command_execution", "mcp_tool_call", "file_change")
            ),
        ]:
            with self.subTest(raw=raw[-80:]), self.assertRaises(ValueError):
                daily.candidates(raw, 1)

    def test_incomplete_duplicate_and_malformed_answers(self):
        for bad in (
            reply(),
            reply(result(URL), result(SECOND)),
            reply(result(URL, index=-1)),
            reply(result(URL, index=0.0)),
            reply(result(URL, index=False)),
            reply(result(URL, status="saved")),
            reply(dict(result(URL), extra=1)),
            event("agent_message", text='{"results": [],"results": []}'),
            b"bad json",
        ):
            with (
                self.subTest(raw=bad),
                self.assertRaises((ValidationError, ValueError)),
            ):
                daily.candidates(search(URL) + b"\n" + bad, 1)


class DailyTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cfg = dict(
            grantRef=GRANT,
            metadata=True,
            management=True,
            titles=True,
            importShares=True,
            revoked=False,
        )
        save(self.root, self.cfg)
        self.items = [work()]
        # Even an accidental call to the default finder cannot start a real CLI.
        self.enterContext(patch.object(daily, "DEFAULT_ROOT", self.root))
        self.cli = self.enterContext(patch.object(daily, "Codex")).return_value
        self.cli.args = [
            "codex",
            "exec",
            "-c",
            'web_search="disabled"',
            "--output-schema",
            "-",
            "-",
        ]
        self.cli.ready = True
        self.process = self.enterContext(patch.object(daily.subprocess, "run"))
        self.process.side_effect = AssertionError("unexpected CLI call")

    def poll(self, ack=None, **cfg):
        body = dict(items=self.items)
        if ack is not None:
            body["ack"] = ack
        return queue.exchange(self.root, {**self.cfg, **cfg}, body)["task"]

    def put(self, url=URL, index=0):
        return queue.enqueue(self.root, GRANT, self.items[index], url, PASSWORD)

    def command(self, mode):
        output = io.StringIO()
        with patch("sys.argv", ["daily.py", mode]), redirect_stdout(output):
            code = daily.main()
        return code, json.loads(output.getvalue())

    def test_permissions_checked_before_discovery(self):
        self.poll()
        for key, value in [
            ("metadata", False),
            ("management", False),
            ("titles", False),
            ("importShares", False),
            ("importShares", "false"),
            ("revoked", True),
        ]:
            with self.subTest(key=key, value=value):
                save(self.root, {**self.cfg, key: value})
                self.assertEqual(self.command("run"), (1, {"status": "disabled"}))
        self.process.assert_not_called()
        self.assertEqual(daily.summary(self.root)["runs"], [])
        with self.assertRaises(Fault) as exc:
            self.poll(revoked=True)
        self.assertEqual(exc.exception.http, 403)

    def test_wait_for_fresh_snapshot_with_current_grant(self):
        self.assertEqual(self.command("run"), (1, {"status": "awaiting_tv"}))
        self.poll(grantRef="other")
        self.assertEqual(self.command("run"), (1, {"status": "awaiting_tv"}))
        now = int(time.time())
        with patch("time.time", return_value=now):
            self.poll()
        for moment in (now - 1, now + queue.MAX_AGE):
            with patch("time.time", return_value=moment):
                self.assertEqual(self.command("run"), (1, {"status": "awaiting_tv"}))
                self.assertFalse(self.put())
        self.process.assert_not_called()

    def test_empty_snapshot_does_not_search(self):
        self.items = []
        self.poll()
        code, status = self.command("run")
        self.assertEqual(code, 0)
        self.assertEqual(status, dict(status="empty", targets=0, candidates=0))
        self.assertEqual(daily.summary(self.root)["runs"][0][1:], ("done", 0, 0))
        self.process.assert_not_called()
        self.assertIsNone(self.poll())

    def test_preview_sends_only_title_hints_to_three_skills(self):
        self.poll()
        captured = {}

        def simulate(args, **options):
            schema = Path(args[args.index("--output-schema") + 1])
            captured.update(path=schema, schema=json.loads(schema.read_bytes()))
            return subprocess.CompletedProcess(
                args, 0, search(URL) + b"\n" + reply(result(URL))
            )

        self.process.side_effect = simulate
        code, data = self.command("preview")
        self.assertEqual(code, 0)
        self.assertEqual(data["candidates"], 1)
        self.assertTrue(data["preview"])
        self.process.assert_called_once()
        args, options = self.process.call_args.args[0], self.process.call_args.kwargs
        self.assertIn('web_search="live"', args)
        self.assertNotIn('web_search="disabled"', args)
        self.assertEqual(captured["path"].parent, Path(options["cwd"]))
        self.assertEqual(captured["schema"], daily.SCHEMA)
        self.assertFalse(Path(options["cwd"]).exists())
        self.assertFalse(options.get("shell"))
        self.assertTrue(options["check"])
        self.assertGreater(options["timeout"], 0)
        self.assertEqual(options["stderr"], subprocess.DEVNULL)
        prompt = options["input"].decode()
        for skill in (
            "ghosten-follow-daily",
            "ghosten-quark-discover",
            "ghosten-quark-verify",
        ):
            self.assertIn("name: " + skill, prompt)
        self.assertNotIn(GRANT, prompt)
        self.assertNotIn(work()["ref"], prompt)
        self.assertEqual(
            json.loads(prompt.splitlines()[-1]),
            [dict(title="样片1", index=0, year=2026, season=2, episode=3)],
        )
        self.assertEqual(
            daily.summary(self.root), dict(scope="follow", runs=[], receipts={})
        )

    def test_run_routes_out_of_order_results_and_clears_private_payload_after_ack(self):
        self.items.append(work(2))
        self.poll()
        stream = (
            search(URL) + b"\n" + reply(result(URL, index=1), result(status="no_match"))
        )
        self.process.side_effect = None
        self.process.return_value = subprocess.CompletedProcess([], 0, stream)
        code, data = self.command("run")
        self.assertEqual((code, data["status"], data["candidates"]), (0, "done", 1))
        task = self.poll()
        self.assertEqual({key: task[key] for key in work()}, work(2))
        self.assertEqual(task["passcode"], PASSWORD)
        with queue.store(self.root) as (db, _):
            body = db.execute("SELECT body FROM queue").fetchone()[0]
            self.assertNotIn(work(2)["title"].encode(), body)
            self.assertNotIn(task["code"].encode(), body)
        self.poll(dict(id=task["id"], status="saved"))
        with queue.store(self.root) as (db, _):
            self.assertEqual(
                db.execute("SELECT state,body FROM queue").fetchall(), [("saved", None)]
            )

    def test_retry_failed_batches_without_replaying_previous_work(self):
        self.items = [work(n) for n in range(5)]
        self.poll()
        find = Mock(side_effect=[[(0, URL, PASSWORD)], ConnectionError("offline")])
        first = daily.run(self.root, find=find)
        self.assertEqual(
            first,
            dict(
                status="incomplete",
                preview=False,
                targets=5,
                candidates=1,
                failed_batches=1,
            ),
        )
        self.assertEqual([len(c.args[0]) for c in find.call_args_list], [4, 1])
        find = Mock(return_value=[(0, URL, PASSWORD)])
        retry = daily.run(self.root, find=find)
        self.assertEqual(retry["status"], "done")
        self.assertEqual(retry["candidates"], 1)
        find.assert_called_once_with([work(4)])
        find.reset_mock()
        self.assertEqual(daily.run(self.root, find=find), dict(status="already_ran"))
        find.assert_not_called()
        self.assertEqual(daily.summary(self.root)["receipts"], {"queued": 2})

    def test_only_new_gaps_after_daily_success_and_promoted_recent(self):
        self.items = [work(), work(2, kind="recent")]
        self.poll()
        finder = Mock(return_value=[(1, URL, PASSWORD)])
        daily.run(self.root, find=finder)
        task = self.poll()
        self.assertFalse(task["save"])
        self.poll(dict(id=task["id"], status="verified"))
        self.assertEqual(daily.run(self.root, find=finder)["status"], "already_ran")
        self.items[1]["kind"] = "follow"
        self.items.append(work(3))
        self.poll()
        finder = Mock(return_value=[(0, URL, PASSWORD)])
        self.assertEqual(daily.run(self.root, find=finder)["status"], "done")
        finder.assert_called_once_with(self.items[1:])
        task = self.poll()
        self.assertTrue(task["save"])
        self.poll(dict(id=task["id"], status="indexed"))
        self._inbox()
        today = daily.datetime.date.today().isoformat()
        report = daily.brief(self.root, today)
        self.assertEqual(len(report["items"]), 3)
        self.assertEqual(report["items"][1]["mode"], "追剧")
        self.assertEqual(
            report["items"][1]["checks"],
            ["已核验文件，未转存", "已建立索引，媒体探测通过"],
        )
        self.assertFalse(daily.brief(self.root, "2001-01-01")["items"])
        self.assertEqual(daily.run(self.root, find=finder)["status"], "already_ran")
        finder.assert_called_once()

    def test_late_follow_wakeup_coalesces_and_guards_scopes(self):
        self.poll()
        finder = Mock(return_value=[])
        daily.run(self.root, find=finder)
        finder.reset_mock()
        wake = daily.IncrementalReview(self.root, GRANT, finder)
        with patch.object(daily.threading, "Timer") as timer:
            self.items.extend([work(2, kind="recent"), work(3)])
            self.poll()
            wake.notify(dict(items=self.items))
            first = timer.call_args.kwargs["args"]
            self.items.append(work(4))
            self.poll()
            wake.notify(dict(items=self.items))
            wake.notify(dict(items=list(reversed(self.items))))
            self.assertEqual(timer.call_count, 2)
            wake._check(*first)
            finder.assert_not_called()
            args = timer.call_args.kwargs["args"]
            wake._check(*args)
            wake._check(*args)
            finder.assert_called_once_with([work(3), work(4)])
            # Revocation after admission and before the timer must prevent work.
            self.items.append(work(5))
            self.poll()
            wake.notify(dict(items=self.items))
            save(self.root, {**self.cfg, "importShares": False})
            wake._check(*timer.call_args.kwargs["args"])
            finder.assert_called_once()

    def test_increment_needs_daily_and_current_grant(self):
        self.poll()
        day = daily.datetime.date.today().isoformat()
        find = Mock(return_value=[])
        late = (day, GRANT, {self.items[0]["ref"]})
        daily.run(self.root, find=find, increment=late)
        self.assertEqual(daily.summary(self.root)["runs"], [])
        self.items = []
        self.poll()
        daily.run(self.root, find=find)
        self.items = [work()]
        self.poll()
        daily.run(self.root, find=find, increment=(day, "old", late[2]))
        find.assert_not_called()
        daily.run(self.root, find=find, increment=late)
        find.assert_called_once_with(self.items)

    def test_running_lease_expires_after_interruption(self):
        day = "2026-01-01"
        now = int(time.time())
        with patch("time.time", return_value=now):
            self.assertTrue(daily.record(self.root, day, "running", 1, 0, True))
            self.assertFalse(daily.record(self.root, day, "running", 1, 0, True))
        with patch("time.time", return_value=now + 7200):
            self.assertTrue(daily.record(self.root, day, "running", 1, 0, True))

    def test_revocation_during_discovery_stops_next_batch(self):
        self.items = [work(n) for n in range(5)]
        self.poll()
        for change in (
            dict(revoked=True),
            dict(grantRef="replacement"),
            dict(importShares=False),
        ):
            with self.subTest(change=change):
                save(self.root, self.cfg)

                def revoke(batch):
                    save(self.root, dict(self.cfg, **change))
                    return [(0, URL, PASSWORD)]

                find = Mock(side_effect=revoke)
                self.assertEqual(
                    daily.run(self.root, find=find)["status"], "incomplete"
                )
                find.assert_called_once()
                self.assertEqual(daily.summary(self.root)["receipts"], {})

    def test_cli_errors_and_status_never_echo_payloads(self):
        self.poll()
        self.process.side_effect = subprocess.TimeoutExpired([URL, PASSWORD, GRANT], 1)
        code, result = self.command("run")
        self.assertEqual(code, 1)
        self.assertEqual(result["status"], "incomplete")
        self.assertTrue(self.put())
        code, summary = self.command("status")
        self.assertEqual(code, 0)
        self.assertEqual(summary["receipts"], {"queued": 1})
        self.assertEqual(summary["runs"][0][1:], ["incomplete", 1, 0])
        self.cli.ready = False
        self.assertEqual(self.command("preview")[1]["status"], "incomplete")
        with patch.object(daily, "load", side_effect=OSError(URL)):
            failure = self.command("run")
        self.assertEqual(failure, (1, dict(status="failed", reason="OSError")))
        for secret in (URL, PASSWORD, GRANT, work()["ref"], work()["title"]):
            self.assertNotIn(secret, str((result, summary, failure)))

    def test_invalid_or_sensitive_snapshot_does_not_replace_valid_one(self):
        self.poll()
        for items in (
            [work(), work()],
            [work(season=True)],
            [work(episode=0)],
            [work(kind="all")],
            [work(ref="w_bad")],
            [work(account="test")],
            [work(title="a@example.org")],
            [work(title="token=example")],
            [work(title="样片.mkv")],
            [work(i) for i in range(121)],
        ):
            with self.subTest(item=items[0]), self.assertRaises((Fault, ValueError)):
                queue.exchange(self.root, self.cfg, dict(items=items))
        self.assertEqual(queue.snapshot(self.root, GRANT)["items"], self.items)

    def test_revalidate_identity_gap_and_grant_before_delivery(self):
        for change in (
            dict(ref=work(2)["ref"]),
            dict(year=2018),
            dict(episode=4),
            dict(season=3),
            dict(kind="recent"),
            dict(title="另一部"),
        ):
            with self.subTest(change=change):
                self.items = [work()]
                self.poll()
                self.assertTrue(self.put())
                self.items = [work(**change)]
                self.assertIsNone(self.poll())
                self.assertFalse(queue.enqueue(self.root, GRANT, work(), URL, PASSWORD))
        self.assertTrue(self.put())
        self.assertIsNone(self.poll(grantRef="new"))
        self.assertIsNone(self.poll())

    def test_only_in_scope_targets_may_save(self):
        self.items = [work(kind="recent")]
        self.poll()
        self.assertTrue(self.put())
        self.assertFalse(self.poll()["save"])
        self.assertIsNone(self.poll(importShares=False))
        self.assertIsNone(self.poll(importShares="false"))
        (self.root / "daily-scope").write_text("recent", encoding="utf8")
        self.assertFalse(self.poll()["save"])
        (self.root / "daily-scope").write_text("library", encoding="utf8")
        self.assertFalse(self.poll()["save"])
        (self.root / "daily-scope").write_text("invalid", encoding="utf8")
        with self.assertRaises(Fault):
            self.poll()

    def test_unwritten_candidates_retry_next_local_day_with_fresh_ack_ids(self):
        midnight = int(time.mktime((2026, 12, 24, 0, 0, 0, 0, 0, -1)))
        for i, state in enumerate(("unavailable", "account_unavailable", "no_space")):
            with self.subTest(state=state):
                self.items = [work(i)]
                with patch("time.time", return_value=midnight - 1):
                    self.poll()
                    self.assertTrue(self.put())
                    first = self.poll()["id"]
                    self.poll(dict(id=first, status=state))
                    self.assertFalse(self.put())
                with patch("time.time", return_value=midnight):
                    self.assertTrue(self.put())
                    retry = self.poll()
                    self.assertNotEqual(first, retry["id"])
                    self.poll(dict(id=first, status="no_space"))
                    self.assertEqual(self.poll(), retry)
                    self.assertFalse(self.put())
                    self.poll(dict(id=retry["id"], status="indexed"))
                with patch("time.time", return_value=midnight + 86400):
                    self.assertFalse(self.put())
                    self.assertFalse(self.put(SECOND))

    def test_offline_queue_and_delayed_failure_are_not_retried_same_day(self):
        now = int(time.time())
        with patch("time.time", return_value=now):
            self.poll()
            self.assertTrue(self.put())
        with patch("time.time", return_value=now + 86400):
            self.assertFalse(self.put())
            (self.root / "daily-scope").write_text("recent", encoding="utf8")
            self.assertFalse(self.put())
            (self.root / "daily-scope").write_text("follow", encoding="utf8")
            self.poll(dict(id=self.poll()["id"], status="unavailable"))
            self.assertFalse(self.put())
        with patch("time.time", return_value=now + 2 * 86400):
            self.assertTrue(self.put())

    def test_old_schema_retry_preserves_legacy_ack_isolation(self):
        now = int(time.time())
        key = queue.slot(self.items[0])
        legacy = hashlib.sha256(
            (GRANT + key + URL.split("/")[-1] + "followfollow").encode()
        ).hexdigest()
        db = sqlite3.connect(self.root / "follow25.sqlite")
        try:
            with db:
                db.execute(
                    "CREATE TABLE queue(id TEXT PRIMARY KEY,grant_id TEXT,slot TEXT,created INTEGER,state TEXT,body BLOB)"
                )
                db.execute(
                    "INSERT INTO queue VALUES(?,?,?,?,?,?)",
                    (legacy, GRANT, key, now, "unavailable", None),
                )
        finally:
            db.close()
        with patch("time.time", return_value=now):
            self.poll()
            self.assertFalse(self.put())
        with patch("time.time", return_value=now + 86400):
            self.assertTrue(self.put())
            retry = self.poll()
            self.poll(dict(id=legacy, status="indexed"))
            self.assertNotEqual(retry["id"], legacy)
            self.assertEqual(self.poll(), retry)

    def test_uncertain_or_written_receipts_do_not_retry_after_body_expires(self):
        now = int(time.time())
        for i, state in enumerate(
            (
                "pending",
                "ambiguous",
                "saved",
                "saved_unverified",
                "duplicate",
                "indexed",
            )
        ):
            with self.subTest(state=state):
                self.items = [work(i)]
                with patch("time.time", return_value=now):
                    self.poll()
                    self.assertTrue(self.put())
                    self.poll(dict(id=self.poll()["id"], status=state))
                with patch("time.time", return_value=now + 3 * 86400):
                    self.assertIsNone(self.poll())
                    self.assertFalse(self.put())
                    self.assertFalse(self.put(SECOND))

    def test_pending_does_not_replay_when_target_disappears_then_returns(self):
        self.poll()
        self.assertTrue(self.put())
        self.poll(dict(id=self.poll()["id"], status="pending"))
        self.items = []
        self.poll()
        self.items = [work()]
        self.assertIsNone(self.poll())
        self.assertFalse(self.put())
        self.assertFalse(self.put(SECOND))

    def test_pending_then_indexed_never_delivers_second_candidate(self):
        self.poll()
        self.assertTrue(self.put())
        self.assertFalse(self.put())
        self.assertTrue(self.put(SECOND))
        task = self.poll()
        self.assertEqual(task["code"], URL.split("/")[-1])
        self.assertTrue(task["save"])
        self.assertIsNone(self.poll(dict(id=task["id"], status="pending")))
        self.assertEqual(self.poll()["id"], task["id"])
        self.assertIsNone(self.poll(dict(id=task["id"], status="indexed")))
        self.assertIsNone(self.poll())
        self.assertFalse(self.put(THIRD))
        self.assertEqual(daily.summary(self.root)["receipts"]["indexed"], 1)

    def test_terminal_receipt_stops_sibling_candidates(self):
        for i, state in enumerate(
            ("verified", "saved", "saved_unverified", "duplicate", "ambiguous")
        ):
            with self.subTest(state=state):
                self.items = [work(i)]
                self.poll()
                self.assertTrue(self.put())
                self.assertTrue(self.put(SECOND))
                self.poll(dict(id=self.poll()["id"], status=state))
                self.assertIsNone(self.poll())

    def test_invalid_ack_leaves_queue_unchanged(self):
        self.poll()
        self.assertTrue(self.put())
        task = self.poll()
        for ack in (
            dict(id="invalid", status="indexed"),
            dict(id=task["id"], status="unknown"),
            dict(id=task["id"], status="indexed", title="extra"),
        ):
            with self.subTest(ack=ack), self.assertRaises(Fault):
                self.poll(ack)
        self.assertEqual(self.poll(), task)

    def test_unavailable_allows_fallback_but_failure_and_replayed_acks_are_scoped(self):
        self.items.append(work(2))
        self.poll()
        self.assertTrue(self.put())
        self.assertTrue(self.put(SECOND))
        self.assertTrue(self.put(index=1))
        ident = self.poll()["id"]
        self.poll(dict(id=ident, status="unavailable"))
        for unknown in ("f" * 64, ident):
            self.poll(dict(id=unknown, status="no_space"))
            self.assertEqual(self.poll()["code"], SECOND.split("/")[-1])
        self.poll(dict(id=self.poll()["id"], status="account_unavailable"))
        self.assertIsNone(self.poll())
        self.assertEqual(
            daily.summary(self.root)["receipts"],
            {"unavailable": 1, "account_unavailable": 2},
        )

    def _index_source(self):
        self.poll()
        self.assertTrue(self.put())
        ack = dict(id=self.poll()["id"], status="indexed")
        self.items = [work(episode=4)]
        self.poll(ack)
        self.assertEqual(
            queue.source_for(self.root, GRANT, self.items[0]), (URL, PASSWORD)
        )

    def test_source_is_encrypted_scoped_and_deleted_on_cancellation(self):
        self._index_source()
        with queue.store(self.root) as (db, _):
            stored = db.execute("SELECT payload FROM sources").fetchone()[0]
            for raw in (URL.rsplit("/", 1)[1], PASSWORD, work()["title"]):
                self.assertNotIn(raw.encode(), stored)
        for wrong in (
            work(2),
            work(year=2025),
            work(season=1),
            work(title="同名"),
            work(kind="recent"),
        ):
            self.assertIsNone(queue.source_for(self.root, GRANT, wrong))
        self.assertIsNone(queue.source_for(self.root, "new", work()))
        self.items = []
        queue.exchange(self.root, self.cfg, dict(items=[], following=[work()["ref"]]))
        self.assertIsNotNone(queue.source_for(self.root, GRANT, work()))
        self.poll()
        self.assertIsNone(queue.source_for(self.root, GRANT, work()))

    def test_reference_expires_and_access_removal_destroys_private_data(self):
        self._index_source()
        with patch.object(
            queue.time, "time", return_value=time.time() + 31 * queue.DAY
        ):
            self.assertIsNone(queue.source_for(self.root, GRANT, work()))
        daily.run(self.root, find=Mock(return_value=[(0, SECOND, PASSWORD)]))
        self.assertTrue(self.poll())
        queue.forget_private(self.root)
        self.assertIsNone(queue.snapshot(self.root, GRANT))
        with queue.store(self.root) as (db, _):
            self.assertEqual(
                db.execute("SELECT state,body FROM queue").fetchall(),
                [("indexed", None)],
            )
            for table in ("checks", "runs", "sources"):
                self.assertEqual(
                    db.execute(f"SELECT count(*) FROM {table}").fetchone()[0], 0
                )

    def test_tv_reviews_old_reference_first_one_fallback_and_evicts_bad_share(self):
        self._index_source()

        def find(rows):
            self.assertEqual(rows, self.items)
            self.assertEqual(self.poll()["code"], URL.rsplit("/", 1)[1])
            return [(0, SECOND, PASSWORD), (0, THIRD, PASSWORD)]

        self.assertEqual(daily.run(self.root, find=find)["candidates"], 2)
        self.assertEqual(
            daily.summary(self.root)["receipts"], {"indexed": 1, "queued": 2}
        )
        self.poll(dict(id=self.poll()["id"], status="share_expired"))
        self.assertIsNone(queue.source_for(self.root, GRANT, work()))
        self.assertEqual(self.poll()["code"], SECOND.rsplit("/", 1)[1])
        self.poll(dict(id=self.poll()["id"], status="indexed"))
        self.assertIsNone(self.poll())
        self.assertEqual(queue.source_for(self.root, GRANT, work()), (SECOND, PASSWORD))

    def _inbox(self):
        thread = "11111111-0000-1111-2222-333333333333"
        inbox = self.root / "inbox"
        marker = inbox / ".sessions" / thread / "ghosten-quark-inbox" / "SKILL.md"
        marker.parent.mkdir(parents=True)
        marker.touch()
        self.enterContext(patch.object(daily, "BASE", self.root))
        self.enterContext(chdir(inbox))
        self.enterContext(patch.dict(daily.os.environ, {"CODEX_THREAD_ID": thread}))

    def test_brief_only_in_dedicated_session_distinguishes_each_reason(self):
        self.items = [work(i) for i in range(4)]
        self.poll()
        raw = (
            search(SECOND)
            + b"\n"
            + reply(
                result(URL),
                result(index=1, status="no_match"),
                result(index=2, status="not_aired"),
                result(index=3, status="uncertain"),
            )
        )
        find = Mock(return_value=daily.candidates(raw, 4))
        daily.run(self.root, preview=True, find=find)
        self.assertEqual(daily.summary(self.root)["runs"], [])
        self.assertEqual(daily.run(self.root, find=find)["status"], "done")
        self.assertEqual(daily.brief(self.root), {"status": "not_this_session"})
        self._inbox()
        report = daily.brief(self.root)
        self.assertEqual(
            [v["status"] for v in report["items"]],
            ["候选缺少检索证据", "没有可信候选", "尚未播出", "播期或版本未确认"],
        )
        self.assertIsNone(self.poll())
        save(self.root, {**self.cfg, "revoked": True})
        self.assertEqual(daily.brief(self.root), {"status": "disabled"})

    def test_new_airing_decision_does_not_inherit_an_older_unavailable_receipt(self):
        self.poll()
        self.put()
        self.poll(dict(id=self.poll()["id"], status="unavailable"))
        find = Mock(
            return_value=daily.candidates(
                search(URL) + b"\n" + reply(result(status="not_aired")), 1
            )
        )
        self.assertEqual(daily.run(self.root, find=find)["status"], "done")
        self._inbox()
        entry = daily.brief(self.root)["items"][0]
        self.assertEqual(entry["status"], "尚未播出")
        self.assertEqual(entry["checks"], ["未能核实目标"])
        status = self.command("status")[1]
        self.assertEqual(status["checks_today"], {"not_aired": 1})
        self.assertEqual(status["receipts"], {"unavailable": 1})

    def test_brief_preserves_both_receipts_and_never_infers_playback(self):
        self.poll()
        daily.run(
            self.root,
            find=Mock(return_value=[(0, URL, PASSWORD), (0, SECOND, PASSWORD)]),
        )
        # Force different seconds without sleeping or crossing a calendar day.
        with queue.store(self.root) as (db, _):
            db.execute("UPDATE queue SET created=strftime('%s',date(created,'unixepoch','localtime'),'01:00:00','utc')")
        for state in ("no_episode", "indexed"):
            self.poll(dict(id=self.poll()["id"], status=state))
        self._inbox()
        report = daily.brief(self.root)
        self.assertEqual(
            report["items"][0]["checks"],
            ["目录未见可确认的该集", "已建立索引，媒体探测通过"],
        )
        for hidden in (
            GRANT,
            "pan.quark.cn",
            URL[-12:],
            SECOND[-12:],
            PASSWORD,
            work()["ref"],
            "已出画",
        ):
            self.assertNotIn(hidden, str(report))

    def test_playback_only_promotes_matching_indexed_active_follow(self):
        self.poll()
        daily.run(self.root, find=Mock(return_value=[(0, URL, PASSWORD)]))
        ident = self.poll()["id"]

        def played(ids, following):
            queue.exchange(
                self.root,
                self.cfg,
                dict(items=self.items, following=following, played=ids),
            )

        active = [work()["ref"]]
        with self.assertRaises(Fault):
            played([URL], active)
        played([ident], active)
        self.assertEqual(daily.summary(self.root)["receipts"], {"queued": 1})
        self.poll(dict(id=ident, status="indexed"))
        played([ident], [])
        played(["0" * 64], active)
        self.assertEqual(daily.summary(self.root)["receipts"], {"indexed": 1})
        played([ident], active)
        self.assertEqual(daily.summary(self.root)["receipts"], {"played": 1})
        self.assertFalse(self.put(SECOND))
        self._inbox()
        report = daily.brief(self.root)
        self.assertEqual(
            report["items"][0]["status"], "实播出画，已确认首帧与时间线推进"
        )
        self.assertNotIn(ident, str(report))

    def test_no_space_stops_later_batches_and_unrelated_pending_share(self):
        self.items = [work(i) for i in range(5)]
        self.poll()
        self.put()
        self.poll(dict(id=self.poll()["id"], status="no_space"))
        find = Mock()
        daily.run(self.root, find=find)
        find.assert_not_called()
        self.assertIsNone(self.poll())
        self._inbox()
        self.assertEqual(
            [v["status"] for v in daily.brief(self.root)["items"]], ["网盘空间不足"] * 5
        )


if __name__ == "__main__":
    unittest.main()
