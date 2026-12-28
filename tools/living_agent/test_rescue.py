"""Offline foreground search tests. No real accounts, CLI, LAN or share service."""

import json
from pathlib import Path
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from follow_store import pack, store
from operations import Fault
from pairing import save
from rescue import Rescue
from voice_channel import CONTEXT_INSTRUCTIONS, SCREEN


class Fake:
    ready = True
    args = ["codex", "exec", 'web_search="disabled"', "--output-schema", "default", "-"]


ROW = dict(
    ref="w_" + "b" * 32, title="测试作品", year=2026, season=2, episode=9, save=True
)
MOVIE = dict(ROW, season=0, episode=0, save=False)
CODES = ("abc012345678", "abc012345679")
BASE = "https://pan.quark.cn/s/"


def events(codes=CODES, hits=CODES, status="found"):
    answer = dict(
        results=[
            dict(
                index=0,
                status=status,
                candidates=[dict(url=BASE + code, passcode="ABCD") for code in codes],
            )
        ]
    )
    return b"\n".join(
        json.dumps(dict(type="item.completed", item=item)).encode()
        for item in (
            dict(type="web_search", results=[BASE + code for code in hits]),
            dict(type="agent_message", text=json.dumps(answer)),
        )
    )


class RescueTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.grant = "g_" + "e" * 32
        self.cfg = dict(
            grantRef=self.grant,
            identify=True,
            titles=True,
            management=True,
            metadata=True,
            importShares=True,
        )
        save(self.root, self.cfg)
        self.now = int(time.time())
        self.fake = Fake()
        model = patch("rescue.execute", return_value=events())
        self.execute = model.start()
        self.addCleanup(model.stop)
        self.reopen()

    def reopen(self):
        if hasattr(self, "agent"):
            self.agent.close()
        self.agent = Rescue(self.root, self.grant, self.fake, lambda: self.now)
        self.addCleanup(self.agent.close)
        self.agent.maintain(self.cfg)

    def start(self, row=ROW):
        result = self.agent.handle("start", row)
        self.assertEqual(result["status"], "pending")
        self.assertRegex(result["id"], "^[a-f0-9]{32}$")
        return result["id"]

    def poll(self, jid):
        end = time.monotonic() + 3
        while True:
            item = self.agent.handle("poll", dict(id=jid))
            if item["status"] != "pending":
                return item
            if time.monotonic() > end:
                self.fail("foreground worker did not finish")
            time.sleep(0.01)

    def ack(self, item, status):
        return self.agent.handle(
            "ack", dict(id=item["id"], task=item["task"]["id"], status=status)
        )["status"]

    def test_pan_warm_is_read_only_no_codex_and_does_not_upgrade_permission(self):
        self.agent.pan.binary.touch()
        seen = []

        def fetch(path, title, stop):
            seen.append(title)
            return [(BASE + CODES[0], "", "测试作品 第2季 第9集")]

        self.agent.pan.fetch = fetch
        warm = self.agent.handle("warm", dict(query=ROW["title"]))
        self.assertIn(warm["status"], ("pending", "hit"))
        self.assertEqual(self.agent.current, {})
        verified = self.poll(self.start(dict(ROW, save=False)))
        self.assertFalse(verified["task"]["save"])
        self.assertEqual(self.ack(verified, "verified"), "verified")
        saved = self.poll(self.start())
        self.assertTrue(saved["task"]["save"])
        self.assertNotEqual(verified["task"]["id"], saved["task"]["id"])
        self.assertEqual(seen, [ROW["title"]])
        self.assertEqual(self.ack(saved, "no_space"), "no_space")
        self.execute.assert_not_called()

    def test_pan_exact_season_before_codex(self):
        self.agent.pan.binary.touch()
        calls = []

        def search(path, title, stop):
            calls.append(title)
            note = "测试作品 第二季" if len(calls) == 2 else "测试作品 第三季"
            return [(BASE + CODES[0], "", note)]

        self.agent.pan.fetch = search
        jid = self.start()
        self.assertEqual(self.poll(jid)["task"]["code"], CODES[0])
        self.assertEqual(calls, ["测试作品", "测试作品 第二季"])
        self.execute.assert_not_called()

    def test_pan_rejected_then_codex_excludes_expired_links(self):
        self.agent.pan.binary.touch()
        self.agent.pan.fetch = lambda *a: [(BASE + CODES[0], "", "测试作品")]
        jid = self.start()
        self.assertEqual(self.ack(self.poll(jid), "no_episode"), "pending")
        self.assertEqual(self.poll(jid)["task"]["code"], CODES[1])
        self.assertEqual(self.execute.call_count, 1)

    def test_pan_grant_revocation_cancels_search(self):
        self.agent.pan.binary.touch()
        import threading

        stop = threading.Event()

        def wait(path, title, cancel):
            if cancel.wait(2):
                stop.set()
            return []

        self.agent.pan.fetch = wait
        self.agent.handle("warm", dict(query=ROW["title"]))
        denied = dict(self.cfg, importShares=False)
        save(self.root, denied)
        self.agent.maintain(denied)
        self.assertTrue(stop.wait(1))
        self.assertFalse(self.agent.pan.items)
        with self.assertRaises(Fault):
            self.agent.handle("warm", dict(query=ROW["title"]))

    def test_pan_issued_only_with_title_and_official_host(self):
        from pansou import parse, ranked

        good = dict(
            url=BASE + CODES[0] + "?from=test",
            note="测试作品 第2季 2026",
            password="Abcd",
        )
        links = [
            good,
            good,
            dict(good, note="测试作品 总目录"),
            dict(good, note="错剧"),
            dict(good, url="https://pan.quark.cn.evil.org/s/" + CODES[1]),
            dict(good, url=BASE + CODES[1], note="测试作品 第1季 2026"),
        ]
        result = parse(
            b"banner\n"
            + json.dumps(dict(data=dict(merged_by_type=dict(quark=links)))).encode(),
            ROW["title"],
        )
        self.assertEqual(ranked(result, ROW), [(BASE + CODES[0], "Abcd")])
        self.assertEqual(ranked(result, dict(ROW, year=2014)), [])

    def test_explicit_episode_dedup_and_recover_pending_ack(self):
        jid = self.start()
        self.assertEqual(self.start(), jid)
        first = self.poll(jid)
        self.assertEqual(first["status"], "candidate")
        task = first["task"]
        self.assertRegex(task["id"], r"^[a-f0-9]{64}$")
        self.assertEqual(
            task,
            dict(**ROW, kind="rescue", id=task["id"], code=CODES[0], passcode="ABCD"),
        )
        self.assertEqual(self.ack(first, "no_episode"), "pending")
        second = self.poll(jid)
        self.assertEqual(second["task"]["code"], CODES[1])
        self.assertNotEqual(task["id"], second["task"]["id"])
        self.assertEqual(self.ack(first, "indexed"), "pending")
        self.assertEqual(self.ack(second, "pending"), "pending")
        self.reopen()
        self.assertEqual(self.poll(jid), second)
        self.assertEqual(self.ack(second, "indexed"), "indexed")
        self.assertEqual(self.start(), jid)
        self.assertEqual(self.poll(jid), dict(id=jid, status="indexed"))
        self.assertEqual(self.execute.call_count, 1)
        with store(self.root) as (db, _):
            self.assertEqual(
                db.execute("SELECT body FROM rescue29").fetchall(), [(None,)]
            )
            for table in ("queue", "sources", "checks", "runs"):
                self.assertEqual(
                    db.execute("SELECT count(*) FROM " + table).fetchone()[0], 0
                )

    def test_movie_search_discloses_only_public_fields_requires_live_url(self):
        self.execute.return_value = events(hits=CODES[1:])
        jid = self.start(MOVIE)
        item = self.poll(jid)
        self.assertFalse(item["task"]["save"])
        self.assertEqual(item["task"]["code"], CODES[1])
        args, kwargs = self.execute.call_args
        self.assertIn('web_search="live"', args[0])
        self.assertIn('web_search="disabled"', self.fake.args)
        self.assertEqual((args[-1], kwargs["task"]), (120, "rescue"))
        prompt = args[2].decode()
        self.assertIn("ghosten-source-rescue", prompt)
        self.assertNotIn("ghosten-follow-daily", prompt)
        for secret in (self.grant, ROW["ref"], "ABCD", *CODES):
            self.assertNotIn(secret, prompt)
        self.assertEqual(
            json.loads(prompt.splitlines()[-1]),
            [dict(title=ROW["title"], year=ROW["year"], season=0, episode=0, index=0)],
        )
        file = (self.root / "follow25.sqlite").read_bytes()
        for private in (ROW["title"], *CODES):
            self.assertNotIn(private.encode(), file)
        self.assertEqual(self.ack(item, "pending"), "pending")
        self.assertEqual(self.poll(jid), item)
        with self.assertRaises(Fault):
            self.ack(item, "indexed")
        self.assertEqual(self.ack(item, "verified"), "verified")
        self.assertEqual(self.poll(jid), dict(id=jid, status="verified"))

    def test_only_new_explicit_save_can_reuse_verified_candidate_with_fresh_id(self):
        read = self.poll(self.start(MOVIE))
        self.assertEqual(self.ack(read, "verified"), "verified")
        self.reopen()
        write = self.poll(self.start(dict(MOVIE, save=True)))
        self.assertTrue(write["task"]["save"])
        self.assertNotEqual(read["id"], write["id"])
        self.assertNotEqual(read["task"]["id"], write["task"]["id"])
        self.assertEqual(read["task"]["code"], write["task"]["code"])
        self.assertEqual(self.execute.call_count, 1)
        self.assertEqual(self.poll(read["id"])["status"], "verified")
        self.assertEqual(self.ack(write, "share_expired"), "pending")
        sibling = self.poll(write["id"])
        self.assertEqual(self.execute.call_count, 2)
        self.assertNotEqual(write["task"]["code"], sibling["task"]["code"])

    def test_corrupt_delivered_candidate_cannot_trigger_another_write(self):
        jid = self.start()
        self.poll(jid)
        with store(self.root) as (db, _):
            db.execute("UPDATE rescue29 SET body=? WHERE id=?", (b"damaged", jid))
        self.assertEqual(self.poll(jid), dict(id=jid, status="failed"))
        self.assertEqual(self.start(), jid)
        self.assertEqual(self.execute.call_count, 1)

    def test_expired_verification_cannot_be_reused(self):
        item = self.poll(self.start(MOVIE))
        self.ack(item, "verified")
        self.now += 601
        self.agent.maintain(self.cfg)
        self.poll(self.start(dict(MOVIE, save=True)))
        self.assertEqual(self.execute.call_count, 2)

    def test_reuse_same_work_hint_then_reject_and_search_without_old_code(self):
        prior = {k: ROW[k] for k in ("title", "year", "season", "ref")}
        prior.update(code=CODES[0], passcode="AZ99")
        with store(self.root) as (db, box):
            db.execute(
                "INSERT INTO sources VALUES(?,?,?,?)",
                (self.grant, ROW["ref"], self.now + 200, pack(box, prior)),
            )
        jid = self.start()
        candidate = self.poll(jid)
        self.execute.assert_not_called()
        self.assertEqual(candidate["task"]["passcode"], "AZ99")
        self.assertEqual(self.ack(candidate, "share_expired"), "pending")
        item = self.poll(jid)
        self.assertEqual(item["task"]["code"], CODES[1])
        self.assertNotIn(b"AZ99", self.execute.call_args.args[2])
        self.assertEqual(self.ack(item, "invalid_data"), "unavailable")

    def test_never_rotate_after_possible_write_or_account_error(self):
        for idx, status in enumerate(
            (
                "no_space",
                "ambiguous",
                "account_unavailable",
                "saved_unverified",
                "duplicate",
                "saved",
                "network_error",
            )
        ):
            jid = self.start(dict(ROW, episode=idx + 1))
            item = self.poll(jid)
            expected = "unavailable" if status == "network_error" else status
            self.assertEqual(self.ack(item, status), expected)
            self.assertEqual(self.poll(jid), dict(id=jid, status=expected))

    def test_public_failure_and_empty_results_do_not_block_retry(self):
        self.execute.side_effect = [
            TimeoutError(),
            ValueError(),
            events(hits=()),
            events(status="not_aired"),
            events(),
        ]
        for state in ("failed", "failed", "empty", "not_aired", "candidate"):
            self.assertEqual(self.poll(self.start())["status"], state)
        self.assertEqual(self.execute.call_count, 5)

    def paused(self):
        started = threading.Event()
        cancelled = threading.Event()

        def stall(args, tmp, prompt, event, *a, **kw):
            started.set()
            if event.wait(3):
                cancelled.set()
            return events()

        self.execute.side_effect = stall
        jid = self.start()
        self.assertTrue(started.wait(2))
        return jid, cancelled

    def test_cancel_during_public_search_discards_even_a_late_result(self):
        jid, cancelled = self.paused()
        self.assertEqual(jid, self.start())
        self.assertEqual(
            self.agent.handle("cancel", dict(id=jid))["status"], "cancelled"
        )
        self.assertTrue(cancelled.wait(1))
        self.reopen()
        self.assertEqual(self.poll(jid), dict(id=jid, status="cancelled"))
        self.assertEqual(self.execute.call_count, 1)

    def test_clean_restart_resumes_unfinished_request_with_same_identity(self):
        jid, cancelled = self.paused()
        self.execute.side_effect = None
        self.reopen()
        self.assertTrue(cancelled.is_set())
        self.assertEqual(self.poll(jid)["status"], "candidate")
        self.assertEqual(self.execute.call_count, 2)

    def test_revocation_drops_results_prevents_replay_and_halts_worker(self):
        first = self.start(dict(ROW, episode=8))
        self.poll(first)
        jid, cancelled = self.paused()
        denied = dict(self.cfg, identify=False)
        save(self.root, denied)
        self.agent.maintain(denied)
        self.assertTrue(cancelled.wait(1))
        with self.assertRaises(Fault):
            self.poll(first)
        save(self.root, self.cfg)
        self.reopen()
        self.assertEqual(self.poll(first)["status"], "ambiguous")
        self.assertEqual(self.poll(jid)["status"], "stale")
        self.assertEqual(first, self.start(dict(ROW, episode=8)))
        self.now += 86400
        self.agent.maintain(self.cfg)
        self.assertEqual(self.poll(first)["status"], "stale")

    def test_strict_input_voice_has_no_model_selected_arguments(self):
        for change in (
            dict(episode=True),
            dict(season=False),
            dict(save=1),
            dict(season=0),
            dict(episode=0),
            dict(url=BASE),
            dict(title="C:/private/secret.mp4"),
            dict(title="https://invalid.example"),
            dict(ref="invalid"),
            dict(year=True),
        ):
            with self.assertRaises(Fault):
                self.start(dict(ROW, **change))
        self.execute.assert_not_called()
        self.assertEqual(SCREEN["parameters"]["properties"], {})
        self.assertIs(SCREEN["parameters"]["additionalProperties"], False)
        for phrase in ("找夸克版", "只查不存", "找了保存", "取消缓存"):
            self.assertIn(phrase, CONTEXT_INSTRUCTIONS)
