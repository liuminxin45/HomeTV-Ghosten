"""Offline tests for constrained voice research and its short-lived ticket."""

import json
from pathlib import Path
import threading
import time
import unittest
from unittest.mock import Mock, patch

from jsonschema import ValidationError

from operations import Fault
from test_daily import event, search
import voice_research as voice


QUESTION = "样片的续集播了吗"
ANSWER = "样片续集尚未开播。"
URL = "https://example.org/public/film"


def output(answer=ANSWER, evidence=URL, **extra):
    obj = dict(answer=answer, evidence=evidence, **extra)
    return event("agent_message", text=json.dumps(obj))


class PublicOnly(unittest.TestCase):
    def setUp(self):
        self.cli = self.enterContext(patch.object(voice, "execute"))
        self.model = Mock(
            args=["codex", "exec", 'web_search="disabled"', "--output-schema", "-", "-"]
        )

    def ask(self, raw):
        self.cli.return_value = raw
        return voice.research(self.model, QUESTION, threading.Event())

    def test_voice_task_scoped_web_search_no_links_in_result(self):
        self.assertEqual(self.ask(search(URL) + b"\n" + output()), ANSWER)
        flags, directory, data, _, timeout = self.cli.call_args.args
        self.assertEqual(self.cli.call_args.kwargs["task"], "voice")
        self.assertIn('web_search="live"', flags)
        self.assertIn('web_search="disabled"', self.model.args)
        self.assertFalse(Path(directory).exists())
        self.assertEqual(json.loads(data.splitlines()[-1]), dict(question=QUESTION))
        self.assertNotIn(QUESTION, flags)
        self.assertEqual(timeout, 120)

    def test_must_cite_actual_https_result_and_not_expose_secrets(self):
        for url in (
            "",
            "http://example.org/film",
            "https://pan.quark.cn/s/test",
            "https://pan.baidu.com/s/test",
            "https://alipan.com/s/test",
        ):
            with self.subTest(evidence=url):
                self.assertEqual(
                    self.ask(search(url) + b"\n" + output(evidence=url)), ""
                )
        self.assertEqual(self.ask(search(URL + "2") + b"\n" + output()), "")
        for answer in (URL, "电话13800000000", "提取码abcd", "剧名.mp4", "测" * 121):
            self.assertEqual(self.ask(search(URL) + b"\n" + output(answer=answer)), "")
        for raw in (
            output(),
            event("command_execution") + b"\n" + search(URL) + b"\n" + output(),
            search(URL) + b"\n" + output(private="no"),
        ):
            with self.assertRaises((ValueError, ValidationError)):
                self.ask(raw)

    def test_private_or_invalid_query_rejected_before_execution(self):
        for value in (
            URL,
            None,
            3,
            "",
            "测" * 97,
            "样片.mp4",
            "电话13800000000",
            "账号:张三",
        ):
            with self.assertRaises(Fault):
                voice.research(self.model, value, threading.Event())
            with self.assertRaises(Fault):
                voice.Research(self.model, time.monotonic).handle(
                    "start", {"question": value}
                )
        with self.assertRaises(Fault):
            voice.Research(self.model, time.monotonic).handle(
                "start", {"question": QUESTION, "save": True}
            )
        self.cli.assert_not_called()


class TicketTests(unittest.TestCase):
    def setUp(self):
        self.now = 1000
        self.slot = voice.Research(Mock(), lambda: self.now)
        self.work = self.enterContext(patch.object(voice, "research"))
        self.addCleanup(self.slot.clear)

    def start(self):
        reply = self.slot.handle("start", {"question": QUESTION})
        self.assertEqual(reply["status"], "pending")
        self.assertEqual(set(reply), {"id", "status"})
        self.assertRegex(reply["id"], r"^[0-9a-f]{32}$")
        return {"id": reply["id"]}

    def result(self, ticket):
        for _ in range(100):
            actual = self.slot.handle("poll", ticket)
            if actual["status"] != "pending":
                return actual
            time.sleep(0.01)
        self.fail("worker did not finish")

    def test_terminal_results_expire_and_diagnostics_never_return(self):
        self.work.side_effect = [ANSWER, "", ValueError("sensitive")]
        for status, answer in (("done", ANSWER), ("empty", ""), ("failed", "")):
            ticket = self.start()
            self.assertEqual(
                self.result(ticket), dict(ticket, status=status, answer=answer)
            )
            with self.assertRaises(Fault) as ex:
                self.start()
            self.assertEqual(ex.exception.http, 429)
            self.now += 91
            with self.assertRaises(Fault):
                self.slot.handle("poll", ticket)
            self.assertIsNone(self.slot.job)

    def test_wrong_ticket_cannot_cancel_and_late_answers_are_discarded(self):
        entered, finished = threading.Event(), threading.Event()

        def slow(model, question, cancel):
            entered.set()
            if cancel.wait(3):
                finished.set()
            return ANSWER

        self.work.side_effect = slow
        for action in ("cancel", "expire"):
            ticket = self.start()
            self.assertTrue(entered.wait(1))
            self.now += 4
            with self.assertRaises(Fault):
                self.start()
            for args in ({"id": "wrong"}, dict(ticket, extra=True)):
                with self.assertRaises(Fault):
                    self.slot.handle("cancel", args)
            self.assertFalse(finished.is_set())
            self.assertEqual(
                self.slot.handle("poll", ticket),
                dict(ticket, status="pending", answer=""),
            )
            if action == "cancel":
                self.assertEqual(
                    self.slot.handle("cancel", ticket), {"status": "cancelled"}
                )
            else:
                self.now += 146
                self.slot.maintain()
            self.assertTrue(finished.wait(1))
            with self.assertRaises(Fault):
                self.slot.handle("poll", ticket)
            self.assertIsNone(self.slot.job)
            entered.clear()
            finished.clear()
