"""Local Codex usage. TV counters are aggregate-only, other sessions are opt-in reads."""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from contextlib import closing
from datetime import date, datetime, timedelta
import io
import json
import os
from pathlib import Path
import sqlite3

DB = "codex-usage.sqlite3"
TASKS = ("identify", "catalog", "follow", "voice", "rescue")
STATUS = ("completed", "failed", "cancelled", "timeout")
FIELDS = (
    "input_tokens",
    "cached_input_tokens",
    "cache_write_input_tokens",
    "output_tokens",
    "reasoning_output_tokens",
)


def counts(usage):
    if (
        not isinstance(usage, dict)
        or not {"input_tokens", "output_tokens"} <= usage.keys()
    ):
        return None
    values = Counter({k: usage.get(k, 0) for k in FIELDS})
    if any(type(v) is not int or not 0 <= v < 2**60 for v in values.values()):
        return None
    if (
        values["cached_input_tokens"] > values["input_tokens"]
        or values["reasoning_output_tokens"] > values["output_tokens"]
    ):
        return None
    return values


def turn_counts(raw):
    """Only the CLI can emit top-level completion events. Never parse model text."""
    result = Counter()
    for line in io.BytesIO(raw or b""):
        if b'"turn.completed"' not in line or len(line) > 65536:
            continue
        try:
            event = json.loads(line)
        except (ValueError, RecursionError):
            continue
        if isinstance(event, dict) and event.get("type") == "turn.completed":
            usage = counts(event.get("usage"))
            if usage is not None:
                result.update(usage)
                result["turns"] += 1
    return result


def record(root, task, status, raw):
    """Increment the paired PC's local ledger. Never interrupt a TV job for metering."""
    if task not in TASKS or status not in STATUS:
        return False
    try:
        usage = turn_counts(raw)
        day = date.today().isoformat()
        # The per-user, private pairing directory already exists when serving requests.
        with closing(sqlite3.connect(root / DB, timeout=1)) as db, db:
            db.execute("""
                CREATE TABLE IF NOT EXISTS usage (
                    day TEXT, task TEXT, status TEXT,
                    calls INTEGER, unreported INTEGER, turns INTEGER,
                    input_tokens INTEGER, cached_input_tokens INTEGER,
                    cache_write_input_tokens INTEGER, output_tokens INTEGER,
                    reasoning_output_tokens INTEGER,
                    PRIMARY KEY(day,task,status)
                )""")
            db.execute(
                """
                INSERT INTO usage VALUES(?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(day,task,status) DO UPDATE SET
                    calls=calls+1, unreported=unreported+excluded.unreported,
                    turns=turns+excluded.turns,
                    input_tokens=input_tokens+excluded.input_tokens,
                    cached_input_tokens=cached_input_tokens+excluded.cached_input_tokens,
                    cache_write_input_tokens=cache_write_input_tokens+excluded.cache_write_input_tokens,
                    output_tokens=output_tokens+excluded.output_tokens,
                    reasoning_output_tokens=reasoning_output_tokens+excluded.reasoning_output_tokens
                """,
                (
                    day,
                    task,
                    status,
                    1,
                    int(not usage["turns"]),
                    usage["turns"],
                    *(usage[k] for k in FIELDS),
                ),
            )
        return True
    except (sqlite3.Error, OSError, TypeError, ValueError, OverflowError):
        return False


def tokens(row):
    out = {k: row[k] for k in FIELDS}
    out["total_tokens"] = row["input_tokens"] + row["output_tokens"]
    return out


def tv_report(root, start, end, task=None, daily=False):
    total = Counter()
    groups, days = defaultdict(Counter), defaultdict(Counter)
    path = root / DB
    first = None
    if path.exists():
        with closing(
            sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)
        ) as db:
            db.row_factory = sqlite3.Row
            first = db.execute("SELECT min(day) FROM usage").fetchone()[0]
            for row in db.execute(
                "SELECT * FROM usage WHERE day BETWEEN ? AND ?",
                (start.isoformat(), end.isoformat()),
            ):
                if task and row["task"] != task:
                    continue
                values = Counter(
                    {k: row[k] for k in (*FIELDS, "calls", "turns", "unreported")}
                )
                values[row["status"]] = row["calls"]
                total.update(values)
                groups[row["task"]].update(values)
                days[row["day"]].update(values)

    def summarize(row):
        return dict(
            **tokens(row),
            **{k: row[k] for k in ("calls", "turns", "unreported", *STATUS)},
        )

    report = dict(
        first_recorded_day=first,
        **summarize(total),
        by_task={k: summarize(v) for k, v in sorted(groups.items())},
    )
    if daily:
        report["by_day"] = {k: summarize(v) for k, v in sorted(days.items())}
    return report


def _recent_lines(stream):
    """Walk the append-only log from the end, skipping oversized attachment lines."""
    pos = stream.seek(0, os.SEEK_END)
    tail = b""
    while pos:
        size = min(256 * 1024, pos)
        pos -= size
        stream.seek(pos)
        parts = stream.read(size).split(b"\n")
        parts[-1] += tail
        tail = parts[0][:65537]
        for index in range(len(parts) - 1, 0, -1):
            yield parts[index]
    if tail:
        yield tail


def session_report(home, start, end, thread=None, daily=False):
    """Read retained logs only on request. One prior sample seeds the date range."""
    total, days = Counter(), defaultdict(Counter)
    seen = set()
    unreadable = invalid = resets = sources = 0
    for folder in ("sessions", "archived_sessions"):
        for path in (home / folder).rglob("rollout-*.jsonl"):
            key = path.stem[-36:]
            if key in seen or (thread and key != thread):
                continue
            try:
                if date.fromtimestamp(path.stat().st_mtime) < start:
                    continue
                newer = None
                newer_day = None
                used = Counter()
                local_days = defaultdict(Counter)
                with path.open("rb") as stream:
                    for line in _recent_lines(stream):
                        if len(line) > 65536 or b'"token_count"' not in line:
                            continue
                        try:
                            event = json.loads(line)
                            payload = event["payload"]
                            if (
                                event["type"] != "event_msg"
                                or payload["type"] != "token_count"
                            ):
                                continue
                            info = payload.get("info")
                            if info is None:
                                continue
                            current = counts(info["total_token_usage"])
                            when = (
                                datetime.fromisoformat(event["timestamp"])
                                .astimezone()
                                .date()
                            )
                        except (
                            KeyError,
                            TypeError,
                            ValueError,
                            AttributeError,
                            RecursionError,
                        ):
                            invalid += 1
                            continue
                        if current is None:
                            invalid += 1
                            continue
                        if when > end:
                            continue
                        if newer is not None and newer != current:
                            # A lower cumulative total in a later event starts a fresh run.
                            if any(
                                newer[k] < current[k]
                                for k in ("input_tokens", "output_tokens")
                            ):
                                delta = newer
                                resets += 1
                            else:
                                delta = newer - current
                            used.update(delta)
                            local_days[newer_day].update(delta)
                        if when < start:
                            break
                        newer, newer_day = current, when.isoformat()
                    else:
                        if newer is not None:
                            used.update(newer)
                            local_days[newer_day].update(newer)
                total.update(used)
                for day, row in local_days.items():
                    days[day].update(row)
                seen.add(key)
                sources += int(bool(used))
            except OSError:
                unreadable += 1
    result = dict(
        **tokens(total),
        sessions_with_usage=sources,
        unreadable_files=unreadable,
        invalid_events=invalid,
        counter_resets=resets,
    )
    if daily:
        result["by_day"] = {k: tokens(v) for k, v in sorted(days.items())}
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--scope", choices=("tv", "sessions", "current", "machine"), default="tv"
    )
    parser.add_argument("--task", choices=TASKS)
    parser.add_argument(
        "--period", choices=("today", "yesterday", "week", "month", "all")
    )
    parser.add_argument("--start", type=date.fromisoformat)
    parser.add_argument("--end", type=date.fromisoformat)
    parser.add_argument("--daily", action="store_true")
    options = parser.parse_args()
    if options.task and options.scope != "tv":
        parser.error("--task requires --scope tv")
    if options.period and (options.start or options.end):
        parser.error("choose either --period or a date range")
    today = date.today()
    yesterday = today - timedelta(days=1)
    first = dict(
        today=today,
        yesterday=yesterday,
        week=today - timedelta(days=today.weekday()),
        month=today.replace(day=1),
        all=date.min,
    )
    start = (
        options.start or first[options.period or ("all" if options.end else "month")]
    )
    end = options.end or (yesterday if options.period == "yesterday" else today)
    if end < start:
        parser.error("end is before start")
    report = dict(
        start=start.isoformat() if start != date.min else None,
        end=end.isoformat(),
        scope=options.scope,
    )
    if options.task:
        report["task"] = options.task
    if options.scope in ("tv", "machine"):
        root = Path(os.environ.get("LOCALAPPDATA", Path.home() / ".local/share"))
        report["tv"] = tv_report(
            root / "GhostenTV/living-agent-v1", start, end, options.task, options.daily
        )
    if options.scope in ("sessions", "current", "machine"):
        home = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex"))
        thread = None
        if options.scope == "current":
            thread = os.environ.get("CODEX_THREAD_ID")
            if not thread:
                parser.error("CODEX_THREAD_ID is unavailable")
        report["retained_sessions"] = session_report(
            home, start, end, thread, options.daily
        )
    report["known_total_tokens"] = sum(
        report[k]["total_tokens"] for k in ("tv", "retained_sessions") if k in report
    )
    print(json.dumps(report, separators=(",", ":")))


if __name__ == "__main__":
    main()
