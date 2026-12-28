"""Read-only search tests. Fake model and synthetic CLI evidence only."""

import json
import threading
import time
import unittest
from unittest.mock import Mock, patch

import catalog_search as catalog
from operations import Fault
from test_daily import event

EVIDENCE = "https://example.org/title/1"
ITEM = dict(
    title="甄嬛传", aliases=["后宫甄嬛传"], year=2011, type="series", summary="测试简介"
)


def response(*rows):
    return (
        event("web_search", action=dict(type="open_page", url=EVIDENCE))
        + b"\n"
        + event("agent_message", text=json.dumps(dict(items=list(rows))))
    )


class Tests(unittest.TestCase):
    def test_cli_works_only_from_cited_evidence_and_never_returns_links(self):
        model = Mock(
            args=["codex", "-c", 'web_search="disabled"', "--output-schema", "-", "-"]
        )
        raw = response(
            dict(ITEM, evidence="https://example.org/unconfirmed"),
            dict(
                ITEM,
                evidence=EVIDENCE,
                aliases=ITEM["aliases"] + ["https://example.org", "密码"],
            ),
            dict(ITEM, evidence=EVIDENCE),
        )
        with patch.object(catalog, "execute", return_value=raw) as cli:
            self.assertEqual(catalog.web_evidence(model, {"query":"ZHZ"}, threading.Event()), [ITEM])
            flags, _, stdin, _, timeout = cli.call_args.args
            self.assertIn('web_search="live"', flags)
            self.assertIn('web_search="disabled"', model.args)
            self.assertIn(b"ZHZ", stdin)
            self.assertNotIn("ZHZ", flags)
            self.assertEqual(timeout, 120)
        with self.assertRaises(ValueError):
            catalog.parse(event("command_execution") + b"\n" + raw)
        with self.assertRaises(ValueError):
            catalog.parse(raw.splitlines()[-1])

    def test_search_snippet_must_correspond_to_a_real_returned_hit(self):
        raw = event(
            "web_search",
            action=dict(type="search", query="甄嬛传"),
            results=[dict(title="甄嬛传", url=EVIDENCE, snippet="2011")],
        )
        answer = dict(
            items=[
                dict(ITEM, evidence=EVIDENCE),
                dict(ITEM, title="未核实的电影", evidence=EVIDENCE + "2"),
            ]
        )
        raw += b"\n" + event("agent_message", text=json.dumps(answer))
        self.assertEqual(catalog.parse(raw), [ITEM])

    def test_rejects_unsafe_query_before_model(self):
        search = catalog.CatalogSearch(Mock(), time.monotonic)
        with patch.object(catalog, "lookup") as api:
            for value in [
                "",
                "  ",
                "https://example.org",
                "密码",
                "/path",
                "a\r\nb",
                "www.example.org",
                "a" * 65,
                "剧名.mkv",
                33,
                "a;echo 1",
            ]:
                with self.assertRaises(Fault):
                    search.handle("search", {"query": value})
            api.assert_not_called()

    def test_cancel_timeout_late_results_expiry(self):
        now = 1000
        slot = catalog.CatalogSearch(Mock(), lambda: now)
        entered, stopped = threading.Event(), threading.Event()

        def wait(model, title, cancel):
            entered.set()
            if cancel.wait(3):
                stopped.set()
            return [ITEM]

        with patch.object(catalog, "lookup", side_effect=wait):
            token = dict(id=slot.handle("search", dict(query="ZHZ"))["id"])
            self.assertTrue(entered.wait(1))
            reply = slot.handle("cancel", token)
            self.assertTrue(stopped.wait(1))
            self.assertEqual(reply, dict(token, status="cancelled", items=[]))
            self.assertEqual(slot.handle("poll", token), reply)
            now += 5
            token = dict(id=slot.handle("search", dict(query="甄嬛传"))["id"])
            now += 121
            self.assertEqual(slot.handle("poll", token)["status"], "failed")
            now += 61
            with self.assertRaises(Fault):
                slot.handle("poll", token)

    def test_does_not_expose_provider_diagnostics(self):
        slot = catalog.CatalogSearch(Mock(), time.monotonic)
        with patch.object(catalog, "lookup", side_effect=ValueError("private text")):
            token = dict(id=slot.handle("search", dict(query="ZHZ"))["id"])
            for _ in range(30):
                reply = slot.handle("poll", token)
                if reply["status"] != "pending":
                    break
                time.sleep(0.02)
            self.assertEqual(reply, dict(token, status="failed", items=[]))
