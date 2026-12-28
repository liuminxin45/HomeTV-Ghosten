"""PC-only realtime budget. No transcripts, upstream IDs, secrets or audio on disk.

Official list prices from docs.volcengine.com/docs/doubao-voice/billing-instructions.
Beijing qwen3.8-omni-flash-realtime from https://help.aliyun.com/zh/model-studio/model-pricing
and https://help.aliyun.com/zh/model-studio/realtime (mono audio and history).
The month is local PC time at session start. The paired server serializes sessions.
"""

from __future__ import annotations

import datetime as dt
from contextlib import closing
import math
from pathlib import Path
import sqlite3
import uuid

# Integer micro-yuan per token. Seeduplex 3.0 reports uncached and cached inputs separately.
RATES = dict(
    text_in=10, audio_in=80, cached_text=5, cached_audio=5, text_out=80, audio_out=300
)
# Micro-yuan per token. Round up once per session, including both the generated
# speech and its transcript. Qwen reports the entire input on every response.
QWEN_RATES = dict(text_in=1.5, audio_in=6, text_out=4.5, audio_out=12)
SCALE = 1_000_000
# If the connection dies between final transcript and response.done, estimate the
# prompt from a measured 2.7.5 turn (3193 uncached + 6144 cached text tokens).
INTERRUPTED_PROMPT = 63_000


def _month():
    return dt.date.today().strftime("%Y-%m")


def _db(root):
    path = Path(root) / "voice_usage.sqlite3"
    path.parent.mkdir(parents=True, exist_ok=True)
    db = sqlite3.connect(path, timeout=1)
    db.execute("""CREATE TABLE IF NOT EXISTS sessions (
        id TEXT PRIMARY KEY, month TEXT, mode TEXT,
        in_bytes INTEGER, out_bytes INTEGER,
        text_in INTEGER, audio_in INTEGER, cached_text INTEGER, cached_audio INTEGER,
        text_out INTEGER, audio_out INTEGER,
        measured_turns INTEGER, estimated_micro INTEGER, total_micro INTEGER
    )""")
    return db


def summary(data_dir, budget_yuan=30, month=None):
    """Shared monthly realtime budget. Keep legacy ASR rows for historical reports only."""
    month = month or _month()
    columns = [
        "in_bytes",
        "out_bytes",
        *RATES,
        "measured_turns",
        "estimated_micro",
        "total_micro",
    ]
    report = dict(month=month, budget_yuan=budget_yuan)
    with closing(_db(data_dir)) as db:
        for mode in ["qwen", "duplex", "asr"]:
            sums = ", ".join(f"COALESCE(SUM({col}),0)" for col in columns)
            row = db.execute(
                f"SELECT count(*), {sums} FROM sessions WHERE month=? AND mode=?",
                (month, mode),
            ).fetchone()
            info = dict(zip(columns, row[1:]), sessions=row[0])
            info["input_seconds"] = info.pop("in_bytes") / 32000
            info["output_seconds"] = info.pop("out_bytes") / 48000
            info["estimated_yuan"] = info.pop("estimated_micro") / SCALE
            info["cost_yuan"] = info.pop("total_micro") / SCALE
            report[mode] = info
    spent = report["duplex"]["cost_yuan"] + report["qwen"]["cost_yuan"]
    report["remaining_yuan"] = max(0, round(budget_yuan - spent, 6))
    return report


def _n(*values):
    return next((v for v in values if type(v) is int and 0 <= v < 1_000_000_000), 0)


def _dict(value):
    return value if isinstance(value, dict) else {}


def _usage(event):
    return _dict(event.get("usage")) or _dict(_dict(event.get("response")).get("usage"))


def parse_usage(event):
    """Read only numeric counters, supporting both nested and flat server formats."""
    u = _usage(event)
    inp = _dict(u.get("input_token_details") or u.get("input_tokens_details"))
    out = _dict(u.get("output_token_details") or u.get("output_tokens_details"))
    cache = _dict(inp.get("cached_tokens_details") or inp.get("cached_token_details"))
    result = {}
    for kind in ("audio", "text"):
        used = _n(inp.get(kind + "_tokens"), u.get("input_" + kind + "_tokens"))
        cached = _n(
            cache.get(kind + "_tokens"),
            inp.get("cached_" + kind + "_tokens"),
            u.get("cached_" + kind + "_tokens"),
        )
        result[kind + "_in"] = used
        result["cached_" + kind] = cached
        result[kind + "_out"] = _n(
            out.get(kind + "_tokens"), u.get("output_" + kind + "_tokens")
        )
    return result


class Meter:
    """Reconcile pending PCM estimates against response.done, including late usage."""

    def __init__(self, data_dir, mode, budget_yuan=30):
        if mode not in ("duplex", "qwen"):
            raise ValueError("unsupported-voice-mode")
        self.root, self.mode, self.month = data_dir, mode, _month()
        self.key = uuid.uuid4().hex
        self.in_bytes = self.out_bytes = self.reported_in = self.reported_out = 0
        self.values = dict.fromkeys(RATES, 0)
        self.turns = 0
        self.missing = 0
        self.limit = round(
            summary(data_dir, budget_yuan, self.month)["remaining_yuan"] * SCALE
        )
        self._seen = set()
        self._pending = {}
        self._context = 0
        self._rates = QWEN_RATES if mode == "qwen" else RATES

    def set_prompt_size(self, byte_count):
        """Reserve up to one token per UTF-8 byte until a real Qwen context is known."""
        if self.mode == "qwen" and not self.turns:
            self._context = _n(byte_count) * QWEN_RATES["text_in"]

    def _qwen_pending(self):
        # PCM16 mono. Charge a minimum of one second for each nonempty stream.
        # This is only a reserve while awaiting the itemized response.done.
        incoming = self.in_bytes - self.reported_in
        outgoing = self.out_bytes - self.reported_out
        return (
            self.missing * self._context
            + (max(1, incoming / 32000) * 7 * QWEN_RATES["audio_in"] if incoming else 0)
            + (
                max(1, outgoing / 48000) * 12.5 * QWEN_RATES["audio_out"]
                if outgoing
                else 0
            )
        )

    @property
    def estimate(self):
        if self.mode == "qwen":
            return math.ceil(sum(self._pending.values()) + self._qwen_pending())
        # Replaced with the actual counters as soon as response.done arrives.
        return math.ceil(
            self.missing * INTERRUPTED_PROMPT
            + (self.in_bytes - self.reported_in) * 500 / 32000
            + (self.out_bytes - self.reported_out) * 7500 / 48000
        )

    @property
    def total(self):
        return self.estimate + math.ceil(
            sum(self.values[k] * v for k, v in self._rates.items())
        )

    @property
    def exhausted(self):
        return self.total >= self.limit

    def _qwen_receipt(self, rid, raw, usage):
        # Qwen's input/output token counts already include their modality splits.
        # If only totals arrived, reserve the pricier audio rate until itemized.
        incoming = _n(raw.get("input_tokens"))
        outgoing = _n(raw.get("output_tokens"))
        total = _n(raw.get("total_tokens"))
        measured = sum(usage.values())
        complete = (
            measured > 0
            and measured >= total
            and usage["text_in"] + usage["audio_in"] >= incoming
            and usage["text_out"] + usage["audio_out"] >= outgoing
        )
        if rid in self._pending:
            # Late usage replaces only its own reserve, never the next turn's PCM.
            if complete:
                del self._pending[rid]
            return complete
        if complete:
            # Future turns include the previous reply at INPUT rates.
            self._context = sum(
                (usage[k + "_in"] + usage[k + "_out"]) * QWEN_RATES[k + "_in"]
                for k in ("audio", "text")
            )
        elif rid is not None:
            reserve = (
                incoming * QWEN_RATES["audio_in"]
                + max(outgoing, total - incoming) * QWEN_RATES["audio_out"]
            )
            self._pending[rid] = max(reserve, self._qwen_pending())
        else:
            # No unique identifier to correlate a later receipt. Retain PCM.
            return False
        self.reported_in, self.reported_out = self.in_bytes, self.out_bytes
        self.missing = max(0, self.missing - 1)
        return complete

    def reconcile(self, event):
        # Multiple response.done events can arrive during cancellation. Use the
        # response ID, not the text or token counters, to identify a replay.
        response = _dict(event.get("response"))
        rid = response.get("id") or event.get("response_id") or event.get("event_id")
        if not isinstance(rid, str) or not 0 < len(rid) <= 256:
            rid = None
        if rid in self._seen:
            return
        usage = parse_usage(event)
        if self.mode == "qwen":
            usage = {k: usage[k] for k in QWEN_RATES}
            if not self._qwen_receipt(rid, _usage(event), usage):
                return
        elif any(usage.values()):
            self.missing = max(0, self.missing - 1)
            if usage["audio_in"] + usage["cached_audio"]:
                self.reported_in = self.in_bytes
            if usage["audio_out"]:
                self.reported_out = self.out_bytes
        else:
            return
        if rid is not None:
            self._seen.add(rid)
        self.turns += 1
        for key, count in usage.items():
            self.values[key] += count

    def save(self):
        if (
            not self.turns
            and not self.in_bytes
            and not self.out_bytes
            and not self.estimate
        ):
            return
        with closing(_db(self.root)) as db, db:
            db.execute(
                "INSERT OR REPLACE INTO sessions VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (
                    self.key,
                    self.month,
                    self.mode,
                    self.in_bytes,
                    self.out_bytes,
                    *self.values.values(),
                    self.turns,
                    self.estimate,
                    self.total,
                ),
            )
