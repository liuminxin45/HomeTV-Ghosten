"""Local read-only report. No network listener, upload, recording of input strings or transcript."""

import argparse
from collections import defaultdict
import concurrent.futures
from datetime import datetime, timezone
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

if __package__:
    from . import trial_log as schema
    from .trial_schema import SCHEMA as TV
else:
    import trial_log as schema
    from trial_schema import SCHEMA as TV

REQUIRED = {"v", "ts", "source", "build", "run", "seq", "module", "event", "status"}
OPTIONAL = {"ms", "metrics", "trace"}
SCENES = (
    "home",
    "library",
    "live",
    "music",
    "mine",
    "search",
    "settings",
    "detail",
    "player",
    "panel",
    "voice",
    "drawer",
    "tabs",
    "burst_home",
    "burst_library",
    "detail_enter",
    "detail_back",
    "vod",
    "burst_vod",
    "repeat",
)
TARGETS = {"tv": "local.ghosten.living", "updater": "local.hometv"}
LIMIT = 8 * 1024 * 1024
BAD = {"error", "timeout"}
SOURCES = {"tv", "updater", "pc", "nas", "release"}
HEX = re.compile(r"[a-f0-9]{16}")


def numeric(value, upper=10**12):
    return type(value) in (float, int) and 0 <= value <= upper


def validate(row, sources):
    """Validate again at read time. Never echo malformed records or unknown fields."""
    if type(row) is not dict or not REQUIRED <= row.keys() <= REQUIRED | OPTIONAL:
        return False
    if any(
        type(row[k]) is not str for k in ("source", "run", "module", "event", "status")
    ):
        return False
    if any(type(row[k]) is not int for k in ("ts", "v", "seq", "build")):
        return False
    if (
        row["v"] != 1
        or row["source"] not in sources
        or row["source"] not in SOURCES
        or not 1 <= row["seq"] <= 2**63 - 1
        or not 1 <= row["build"] < 2**31
        or not 0 < row["ts"] < 32503680000000
        or not HEX.fullmatch(row["run"])
        or row["status"] not in schema.STATUSES
    ):
        return False
    if "trace" in row and (
        type(row["trace"]) is not str or not HEX.fullmatch(row["trace"])
    ):
        return False
    if "ms" in row and (
        type(row["ms"]) is not int or not numeric(row["ms"], 604800000)
    ):
        return False
    tv = row["source"] in TARGETS
    allowed = TV["events"] if tv else schema.EVENTS
    metrics = TV["metrics"] if tv else schema.METRICS
    data = row.get("metrics", {})
    return (
        row["event"] in allowed.get(row["module"], ())
        and type(data) is dict
        and len(data) <= 24
        and all(key in metrics and numeric(value) for key, value in data.items())
    )


def parse(blobs, sources):
    rows = []
    invalid = 0
    seen = set()
    for blob in blobs:
        for line in blob.splitlines():
            if not line.strip():
                continue
            try:
                if len(line) > 4096:
                    raise ValueError()
                row = json.loads(line)
                if not validate(row, sources):
                    raise ValueError()
                key = (row["source"], row["run"], row["seq"])
                if key not in seen:
                    rows.append(row)
                    seen.add(key)
            except (ValueError, TypeError, RecursionError, OverflowError):
                invalid += 1
    return rows, invalid


def files(directory):
    if not directory.is_dir() or directory.is_symlink():
        raise FileNotFoundError()
    candidates = sorted(
        (p for p in directory.iterdir() if schema.FILE.fullmatch(p.name)), reverse=True
    )
    for p in candidates[:8]:
        if p.is_symlink() or not p.is_file() or p.stat().st_size > 1024 * 1024:
            continue
        try:
            with p.open("rb") as f:
                yield f.read(1024 * 1024)
        except FileNotFoundError:  # concurrent sweep
            continue


def tvdata(adb, device, source):
    # The TV and updater own separate providers. No logcat fallback, screen
    # capture, component start, input injection, credential or root command.
    uri = "content://" + TARGETS[source] + ".trial/events"
    cmd = [adb, "-s", device, "exec-out", "content", "read", "--uri", uri]
    result = subprocess.run(
        cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=15, check=True
    )
    if len(result.stdout) > LIMIT or (
        result.stdout.strip() and not result.stdout.lstrip().startswith(b"{")
    ):
        raise ValueError()
    return [result.stdout]


def stamp(ts):
    return (
        datetime.fromtimestamp(ts / 1000, timezone.utc)
        .astimezone()
        .isoformat(timespec="seconds")
    )


def pct(values, ratio):
    if not values:
        return None
    data = sorted(values)
    return data[max(0, math.ceil(len(data) * ratio) - 1)]


MUSIC_AUTH = ("qr_request", "qr_poll", "identity", "commit", "website", "web_wait", "web_qr", "web_grant",
              "web_clear", "web_connect", "web_render", "web_prepare", "web_original",
              "web_document", "web_assets", "web_scripts", "web_login_frame", "web_renderer", "web_open_panel",
              "phone_open", "phone_button", "phone_loading", "phone_wait", "phone_renderer", "phone_page",
              "pad_offer", "pad_confirmed", "official_launch")


def scene(row):
    index = row.get("metrics", {}).get("scene")
    if row.get("module") == "music" and row.get("event") == "auth":
        return MUSIC_AUTH[index - 1] if type(index) is int and 1 <= index <= len(MUSIC_AUTH) else None
    return SCENES[index] if type(index) is int and 0 <= index < len(SCENES) else None


def aggregate(rows):
    groups = defaultdict(list)
    for r in rows:
        groups[r["source"], r["build"], r["module"], r["event"], scene(r) or ""].append(
            r
        )
    result = []
    for (source, build, module, event, page), items in sorted(groups.items()):
        durations = [
            r["ms"]
            for r in items
            if "ms" in r and r["status"] not in ("start", "skip", "cancel")
        ]
        g = dict(
            source=source,
            build=build,
            module=module,
            event=event,
            scene=page,
            n=len(items),
            errors=sum(r["status"] in BAD for r in items),
            warnings=sum(r["status"] == "warn" for r in items),
            skipped=sum(r["status"] == "skip" for r in items),
            cancelled=sum(r["status"] == "cancel" for r in items),
            timed=len(durations),
            p50_ms=pct(durations, 0.50),
            p95_ms=pct(durations, 0.95),
            max_ms=max(durations, default=None),
            latest=stamp(max(r["ts"] for r in items)),
        )
        m = [r.get("metrics", {}) for r in items]
        if event in ("interaction", "present"):
            valid = [
                i
                for i in m
                if i.get("fps", 0) > 0
                and i.get("intervals", 0) > 0
                and not i.get("partial")
                and not i.get("diagnostic")
            ]
            intervals = sum(i["intervals"] for i in valid)
            g.update(
                valid=len(valid),
                excluded=len(items) - len(valid),
                intervals=intervals,
                fps=round(intervals / sum(i["intervals"] / i["fps"] for i in valid), 2)
                if valid
                else None,
                low_fps=min((i["fps"] for i in valid), default=None),
                over=sum(i.get("over_budget", 0) for i in valid),
                max_gap_ms=round(
                    max((i.get("max_gap_us", 0) for i in valid), default=0) / 1000, 2
                )
                if valid
                else None,
            )
            for k in ("build_p95_us", "raster_p95_us", "input_us"):
                values = [i[k] for i in valid if k in i]
                if values:
                    g["max_" + k] = max(values)
        if (module, event) == ("player", "startup_path"):
            # Never turn a seek echo, a fixture or a missing value into playback.
            buckets = defaultdict(list)
            for row, fields in zip(items, m):
                kind = "diagnostic" if fields.get("diagnostic") else "home"
                mode = "switch" if fields.get("automatic") else "open"
                key = f"{kind}/{mode}/{fields.get('code', 0)}"
                buckets[key].append((row, fields))
            paths = {}
            for key, pairs in sorted(buckets.items()):
                verified = [(r, f) for r, f in pairs if r["status"] == "ok" and f.get("rendered") == 1]
                data = dict(n=len(pairs), verified=len(verified),
                            cancelled=sum(r["status"] == "cancel" for r, _ in pairs),
                            failed=sum(r["status"] in BAD for r, _ in pairs))
                for metric in ("ms", "lookup_ms", "select_ms", "resolve_ms", "byte_ms",
                               "probe_ms", "decode_ms", "first_ms"):
                    source_values = [r if metric == "ms" else f for r, f in verified]
                    values = [item[metric] for item in source_values if metric in item]
                    if values:
                        data[metric] = dict(n=len(values), p50=pct(values, 0.50), p95=pct(values, 0.95))
                paths[key] = data
            # The generic time statistic would pool failed attempts and successful starts.
            for field in ("timed", "p50_ms", "p95_ms", "max_ms"):
                g.pop(field, None)
            g["paths"] = paths
        if (module, event) == ("player", "flow"):
            # Sum sampled seconds before dividing. Never double-count buffer
            # events, optimistic startup, QA fixtures or unobserved time.
            routes = {}
            for entry in m:
                if entry.get("diagnostic"):
                    continue
                observed = entry.get("observed_ms",0)
                blocked = entry.get("stall_ms",-1)
                if observed <= 0 or not 0 <= blocked <= observed:
                    continue
                code = entry.get("code",0)
                stats = routes.setdefault(code,dict(observed_ms=0,stall_ms=0))
                stats["observed_ms"] += observed
                stats["stall_ms"] += blocked
                stats["stall_percent"] = round(100 * stats["stall_ms"]/stats["observed_ms"], 3)
            g["flow"] = routes
        if event == "dropped":
            g["lost"] = sum(i.get("count", 0) for i in m)
        result.append(g)
    return result


def collect(name, source, reader):
    try:
        rows, bad = parse(reader(), {source})
        return (
            name,
            rows,
            dict(
                state="ok" if rows else "empty",
                invalid=bad,
                records=len(rows),
                last=stamp(max(r["ts"] for r in rows)) if rows else None,
            ),
        )
    except (OSError, ValueError, subprocess.SubprocessError):
        return name, [], dict(state="unavailable", invalid=0, records=0, last=None)


def selected(rows, args, now):
    cutoff = now - args.hours * 3600000
    return sorted(
        (
            r
            for r in rows
            if cutoff <= r["ts"] <= now + 60000
            and (not args.source or r["source"] == args.source)
            and (not args.module or r["module"] == args.module)
            and (not args.event or r["event"] == args.event)
            and (not args.scene or scene(r) == args.scene)
            and (not args.build or r["build"] == args.build)
            and (not args.trace or r.get("trace") == args.trace)
            and (not args.status or r["status"] == args.status)
            and (not args.errors or r["status"] in BAD)
        ),
        key=lambda r: (r["ts"], r["run"], r["seq"]),
    )


def show(report):
    print("采集端   状态   可读条数   无效行   最后记录（本地时间）")
    for src, data in report["coverage"].items():
        print(src, data["state"], data["records"], data["invalid"], data["last"] or "—")
    print("窗口内", report["count"], "条。分组按来源、构建和模块区分。")
    for g in report["groups"]:
        name = f"{g['source']}@{g['build']} {g['module']}.{g['event']} " + g["scene"]
        print(
            f"{name}  n={g['n']} 异常={g['errors']} 警告={g['warnings']} 跳过={g['skipped']} 取消={g['cancelled']}",
            f" P50/P95/最大={g['p50_ms']}/{g['p95_ms']}/{g['max_ms']}ms"
            if g.get("timed")
            else "",
        )
        if "valid" in g:
            label = "Flutter 构帧" if g["module"] == "ui" else "SurfaceFlinger 上屏"
            print(
                f"  {label} FPS={g['fps'] or '—'} 最低段={g['low_fps'] or '—'} 最长间隔={g['max_gap_ms'] or '—'}ms",
                f"超预算={g['over']}/{g['intervals']} 排除={g['excluded']}",
            )
        for name, stats in g.get("paths", {}).items():
            first = stats.get("first_ms", {})
            print(f"  {name} 原生确认 {stats['verified']}/{stats['n']} 取消 {stats['cancelled']} "
                  f"失败 {stats['failed']} 出画 P50/P95 {first.get('p50','—')}/{first.get('p95','—')} ms")
        for code, stats in g.get("flow",{}).items():
            print(f"  线路类别 {code} 观测 {stats['observed_ms']}ms 卡顿 {stats['stall_ms']}ms 占比 {stats['stall_percent']}%")
        if "lost" in g:
            print("  丢弃", g["lost"])
    for r in report["recent"]:
        print(
            stamp(r["ts"]),
            r["source"],
            r["module"] + "." + r["event"],
            r["status"],
            str(r.get("ms", "—")) + "ms",
            r.get("trace", ""),
            json.dumps(r.get("metrics", {}), separators=(",", ":")),
        )


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument(
        "--root",
        type=Path,
        default=Path(os.environ.get("LOCALAPPDATA", str(Path.home())))
        / "GhostenTV"
        / "trial",
    )
    p.add_argument("--device", help="ADB serial of an already authorized TV")
    p.add_argument("--nas", type=Path, help="Private Ghosten media runtime directory")
    p.add_argument("--updates", type=Path, help="Private GhostenUpdates directory")
    p.add_argument(
        "--adb",
        default=shutil.which("adb")
        or str(
            Path(os.environ.get("LOCALAPPDATA", "")) / "HomeTV/platform-tools/adb.exe"
        ),
    )
    p.add_argument("--hours", type=float, default=24)
    p.add_argument("--source", choices=sorted(SOURCES))
    for key in ("module", "event", "trace", "status"):
        p.add_argument("--" + key)
    p.add_argument("--build", type=int)
    p.add_argument("--scene", choices=SCENES + MUSIC_AUTH)
    p.add_argument("--errors", action="store_true")
    p.add_argument("--recent", type=int, default=10)
    p.add_argument("--format", choices=["text", "json", "jsonl"], default="text")
    args = p.parse_args()
    if (
        not 0 < args.hours <= 168
        or not 0 <= args.recent <= 500
        or args.trace
        and not HEX.fullmatch(args.trace)
    ):
        p.error(
            "Expected 0 < hours <= 168, 0 <= recent <= 500, and a 16-hex trace if supplied"
        )
    readers = [
        (src, src, lambda src=src: files(args.root / src)) for src in ("pc", "release")
    ]
    if args.nas:
        readers.append(("nas", "nas", lambda: files(args.nas / "trial")))
    if args.updates:
        readers.append(("feed", "release", lambda: files(args.updates / "trial")))
    if args.device:
        readers.extend(
            (src, src, lambda src=src: tvdata(args.adb, args.device, src))
            for src in TARGETS
        )
    if args.source:
        readers = [r for r in readers if r[1] == args.source]
    if not readers:
        p.error("This source requires --device or --nas")
    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as pool:
        batches = list(pool.map(lambda inp: collect(*inp), readers))
    coverage = {key: data for key, _, data in batches}
    rows = selected(
        (r for _, part, _ in batches for r in part), args, int(time.time() * 1000)
    )
    report = dict(
        coverage=coverage,
        count=len(rows),
        groups=aggregate(rows),
        recent=rows[-args.recent :] if args.recent else [],
    )
    if args.format == "json":
        print(json.dumps(report, separators=(",", ":")))
    elif args.format == "jsonl":
        for r in rows:
            print(json.dumps(r, separators=(",", ":")))
    else:
        show(report)
    return 2 if all(d["state"] == "unavailable" for d in coverage.values()) else 0


if __name__ == "__main__":
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    sys.exit(main())
