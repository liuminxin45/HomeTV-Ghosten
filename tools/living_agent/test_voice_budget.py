"""Synthetic, isolated checks for realtime provider accounting."""

from contextlib import closing
from pathlib import Path
import tempfile
import unittest

import voice_budget as budget


def receipt(rid):
    # Values from the Alibaba Cloud Realtime server-events response.done example.
    return dict(
        type="response.done",
        response=dict(
            id=rid,
            usage=dict(
                total_tokens=377,
                input_tokens=336,
                output_tokens=41,
                input_tokens_details=dict(text_tokens=228, audio_tokens=108),
                output_tokens_details=dict(text_tokens=9, audio_tokens=32),
            ),
        ),
    )


class VoiceBudgetTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def test_beijing_audio_and_transcript_both_counted_and_replay_ignored(self):
        meter = budget.Meter(self.root, "qwen")
        event = receipt("response-private-id")
        event["response"]["output"] = [{"transcript": "sensitive-transcript"}]
        meter.in_bytes, meter.out_bytes = 32000, 48000
        meter.missing = 1
        meter.set_prompt_size(2000)
        meter.reconcile(event)
        meter.save()
        # 228*1.5 + 108*6 + 9*4.5 + 32*12 = 1414.5 micro-yuan.
        self.assertEqual(meter.total, 1415)
        self.assertEqual(meter.estimate, 0)
        meter.reconcile(dict(event, event_id="a-different-message"))
        meter.save()
        self.assertEqual(meter.turns, 1)
        self.assertEqual(meter.total, 1415)
        meter.missing = 1
        self.assertEqual(meter.estimate, 1196)  # 237 text + 140 audio as next input
        meter.reconcile(receipt("new-response"))
        meter.save()
        used = budget.summary(self.root)["qwen"]
        self.assertEqual(used["cost_yuan"], 0.002829)
        self.assertEqual(used["estimated_yuan"], 0)
        self.assertEqual(used["measured_turns"], 2)
        self.assertEqual(used["sessions"], 1)
        self.assertEqual(sum(used[k] for k in budget.RATES), 754)
        raw = (self.root / "voice_usage.sqlite3").read_bytes()
        self.assertNotIn(b"sensitive-transcript", raw)
        self.assertNotIn(b"response-private-id", raw)

    def test_missing_uses_pcm_duration_and_optional_prompt_reserve(self):
        meter = budget.Meter(self.root, "qwen", 0.000342)
        meter.set_prompt_size(100)
        self.assertEqual(meter.estimate, 0)
        meter.in_bytes, meter.out_bytes = 640, 960
        self.assertEqual(meter.estimate, 42 + 150)
        self.assertFalse(meter.exhausted)
        meter.missing = 1
        self.assertTrue(meter.exhausted)
        meter.in_bytes, meter.out_bytes = 64000, 72000
        self.assertEqual(meter.estimate, 84 + 225 + 150)
        meter.save()
        used = budget.summary(self.root)["qwen"]
        self.assertEqual(used["estimated_yuan"], 0.000459)
        self.assertEqual(used["cost_yuan"], used["estimated_yuan"])
        self.assertEqual(used["measured_turns"], 0)

    def test_missing_then_late_receipt_preserves_another_turn(self):
        meter = budget.Meter(self.root, "qwen")
        meter.in_bytes = 32000
        missing = dict(response=dict(id="a"))
        meter.reconcile(missing)
        meter.reconcile(missing)
        meter.in_bytes += 32000
        meter.out_bytes = 48000
        self.assertEqual(meter.estimate, 42 + 42 + 150)
        meter.reconcile(receipt("a"))
        self.assertEqual(meter.estimate, 42 + 150)
        meter.reconcile(receipt("b"))
        self.assertEqual(meter.estimate, 0)
        self.assertEqual(meter.total, 2829)

    def test_aggregate_only_is_an_estimate_not_an_itemized_receipt(self):
        meter = budget.Meter(self.root, "qwen")
        incomplete = receipt("summary")
        usage = incomplete["response"]["usage"]
        del usage["output_tokens_details"]
        meter.reconcile(incomplete)
        self.assertEqual(meter.estimate, 336 * 6 + 41 * 12)
        self.assertEqual(meter.turns, 0)
        meter.reconcile(receipt("summary"))
        self.assertEqual(meter.total, 1415)
        self.assertEqual(meter.estimate, 0)

    def test_budget_is_shared_both_ways_excluding_legacy_asr(self):
        meter = budget.Meter(self.root, "qwen")
        meter.reconcile(receipt("one"))
        meter.save()
        self.assertTrue(budget.Meter(self.root, "duplex", 0.001415).exhausted)
        other = budget.Meter(self.root, "duplex", 0.001715)
        self.assertFalse(other.exhausted)
        other.reconcile(dict(usage=dict(output_audio_tokens=1)))
        other.save()
        self.assertTrue(other.exhausted)
        self.assertTrue(budget.Meter(self.root, "qwen", 0.001715).exhausted)
        self.assertTrue(budget.Meter(self.root, "qwen", 0).exhausted)
        with closing(budget._db(self.root)) as db, db:
            db.execute(
                "INSERT INTO sessions (id, month, mode, total_micro) VALUES (?,?,?,?)",
                ("old", meter.month, "asr", 900000),
            )
        usage = budget.summary(self.root, 1)
        self.assertEqual(usage["asr"]["cost_yuan"], 0.9)
        self.assertEqual(usage["duplex"]["cost_yuan"], 0.0003)
        self.assertEqual(usage["remaining_yuan"], 0.998285)
        self.assertEqual(budget.summary(self.root, 1, "1999-01")["remaining_yuan"], 1)
        with self.assertRaises(ValueError):
            budget.Meter(self.root, "asr")
