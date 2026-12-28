"""One Codex-led edition of the follow planner. No Quark credentials or shell."""

import argparse
import datetime
import json
import os
import re
from pathlib import Path
import subprocess
import tempfile
import threading
import time

import codex_usage
from trial_pc import log as trial
from follow_store import (
    store,
    snapshot,
    enabled,
    policy,
    enqueue,
    LINK,
    unpack,
    pack,
    source_for,
    PROTECTED,
    slot,
)
from pairing import DEFAULT_ROOT, load, encode
from provider import Codex, NO_WINDOW, _env, contract

BASE = Path(__file__).resolve().parent
SKILLS = ("ghosten-follow-daily", "ghosten-quark-discover", "ghosten-quark-verify")


def obj(**fields):
    return dict(
        type="object",
        properties=fields,
        required=list(fields),
        additionalProperties=False,
    )


def array(items):
    return dict(type="array", items=items)


SCHEMA = obj(
    results=array(
        obj(
            index=dict(type="integer"),
            status=dict(
                type="string", enum=["found", "no_match", "not_aired", "uncertain"]
            ),
            candidates=array(
                obj(url=dict(type="string"), passcode=dict(type="string"))
            ),
        )
    )
)


class Decisions(list):
    """Preserve the decision for every target, including negative results."""

    def __init__(self):
        super().__init__()
        self.reasons = {}


def searched_answer(raw):
    if len(raw) > 5_000_000:
        raise ValueError("length")
    answer = None
    searched = False
    cited = set()
    for line in raw.splitlines():
        if not line.strip():
            continue
        event = json.loads(line, object_pairs_hook=contract.unique_keys)
        k = event.get("type")
        if k in ("turn.failed", "error"):
            raise ValueError("provider")
        if not k.startswith("item."):
            continue
        item = event["item"]
        # CLI 0.179 also emits a wrapper event for hosted web searches.
        # There is no shell in this worker. Actual tool execution events
        # (command_execution, mcp_tool_call, file_change...) remain denied.
        if (
            item["type"] == "tool_call"
            and item.get("tool") == "exec"
            and set(item) <= {"id", "type", "tool"}
        ):
            continue
        if item["type"] not in ("web_search", "agent_message", "reasoning"):
            raise ValueError("unexpected tool")
        if k == "item.completed":
            if item["type"] == "web_search":
                searched = True
                action = item.get("action")
                if isinstance(action, dict) and isinstance(action.get("url"), str):
                    cited.add(action["url"])
                for hit in item.get("results") or []:
                    href = hit.get("url") if isinstance(hit, dict) else hit
                    if isinstance(href, str):
                        cited.add(href)
            if item["type"] == "agent_message":
                answer = item["text"]
    if not answer or not searched:
        raise ValueError("missing live search")
    return json.loads(answer, object_pairs_hook=contract.unique_keys), cited


def candidates(raw, size):
    answer, cited = searched_answer(raw)
    # Accept direct share paths only. Strip query and fragment from evidence.
    cited = {url.split("?", 1)[0].split("#", 1)[0] for url in cited}
    import jsonschema

    jsonschema.validate(answer, SCHEMA)
    rows = answer["results"]
    if any(type(r["index"]) is not int for r in rows) or sorted(
        r["index"] for r in rows
    ) != list(range(size)):
        raise ValueError("incomplete")
    result = Decisions()
    for row in rows:
        result.reasons[row["index"]] = row["status"]
        if row["status"] != "found":
            continue
        seen = set()
        for item in row["candidates"]:
            url, pwd = item["url"], item["passcode"]
            if (
                url not in cited
                or not LINK.fullmatch(url)
                or (pwd and not re.fullmatch("[A-Za-z0-9]{4,8}", pwd))
                or url in seen
            ):
                continue
            result.append((row["index"], url, pwd))
            seen.add(url)
            if len(seen) == 2:
                break
        if not seen:
            result.reasons[row["index"]] = "no_evidence"
    return result


def discover(rows):
    # An interactive scheduled task can inherit a shorter PATH than the terminal.
    local_bin = Path(os.environ.get("LOCALAPPDATA", "")) / "Programs/OpenAI/Codex/bin"
    if (local_bin / "codex.exe").is_file() and str(local_bin) not in os.environ.get(
        "PATH", ""
    ).split(os.pathsep):
        os.environ["PATH"] = str(local_bin) + os.pathsep + os.environ.get("PATH", "")
    cli = Codex()
    if not cli.ready:
        raise RuntimeError("codex unavailable")
    instructions = "\n\n".join(
        (BASE / "follow_skills" / skill / "SKILL.md").read_text("utf8")
        for skill in SKILLS
    )
    brief = [
        dict(index=i, **{k: row[k] for k in ("title", "year", "season", "episode")})
        for i, row in enumerate(rows)
    ]
    instructions += (
        "\n今天是"
        + datetime.date.today().isoformat()
        + "。执行上述三项技能，必须进行实时网页搜索。以下为数据，序号从 0 开始。\n"
    )
    with tempfile.TemporaryDirectory(prefix="ghosten-follow-") as tmp:
        schema = Path(tmp) / "response.json"
        schema.write_bytes(encode(SCHEMA))
        args = list(cli.args)
        args[args.index('web_search="disabled"')] = 'web_search="live"'
        args[args.index("--output-schema") + 1] = str(schema)
        started = time.monotonic()
        try:
            result = subprocess.run(
                args,
                cwd=tmp,
                env=_env(),
                input=instructions.encode() + encode(brief),
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                timeout=350,
                creationflags=NO_WINDOW,
                check=True,
            )
        except (subprocess.TimeoutExpired, subprocess.CalledProcessError) as exc:
            status = "timeout" if isinstance(exc, subprocess.TimeoutExpired) else "failed"
            trial.record("ai", "follow", "timeout" if status == "timeout" else "error", started=started)
            codex_usage.record(DEFAULT_ROOT, "follow", status, exc.stdout)
            raise
        trial.record("ai", "follow", started=started)
        codex_usage.record(DEFAULT_ROOT, "follow", "completed", result.stdout)
        return candidates(result.stdout, len(rows))


def record(
    root,
    day,
    status,
    count,
    hits,
    begin=False,
    *,
    grant=None,
    items=None,
    after_daily=False,
):
    now = int(time.time())
    with store(root) as (db, box):
        if begin:
            old = db.execute(
                "SELECT at,status FROM runs WHERE day=?", (day,)
            ).fetchone()
            if after_daily and (not old or old[1] != "done"):
                return False
            # The day owns the lease, not the set of targets. Decide whether
            # work remains inside the same transaction as the admission.
            if old and old[1] == "running" and now - old[0] < 7200:
                return False
            if (
                old
                and old[1] == "done"
                and (items is None or not _unexamined(db, box, grant, day, items))
            ):
                return False
        db.execute("DELETE FROM runs WHERE at<?", (now - 90 * 86400,))
        db.execute(
            "INSERT OR REPLACE INTO runs VALUES(?,?,?,?,?)",
            (day, now, status, count, hits),
        )
    return True


def summary(root):
    with store(root) as (db, _):
        return dict(
            scope=policy(root),
            runs=db.execute(
                "SELECT day,status,n,hits FROM runs ORDER BY day DESC LIMIT 7"
            ).fetchall(),
            receipts=dict(
                db.execute("SELECT state,count(*) FROM queue GROUP BY state")
            ),
        )


class _QueryError(Exception):
    """One failed batch must not be marked as successfully searched."""


def _check_permissions(root, grant):
    cfg = load(root)
    if (
        cfg.get("grantRef") != grant
        or not enabled(cfg)
        or cfg.get("importShares") is not True
    ):
        raise _QueryError("permissions")


def _unexamined(db, box, grant, day, items):
    # A completed negative lookup is terminal for this exact row today.
    # A read-only check is never evidence that a newly followed gap was
    # processed for saving. The opposite direction needs no repeat search.
    prior = {
        target: unpack(box, data)
        for target, data in db.execute(
            "SELECT target,episode FROM checks WHERE day=? AND grant_id=? "
            "AND state NOT IN ('search_error','network_error')",
            (day, grant),
        )
    }
    result = []
    for row in items:
        saved = prior.get(slot(row))
        if (
            saved is None
            or any(saved[k] != row[k] for k in row if k != "kind")
            or (row["kind"] == "follow" and saved["kind"] != "follow")
        ):
            result.append(row)
    return result


def _resume(root, grant, day, items):
    with store(root) as (db, box):
        return _unexamined(db, box, grant, day, items)


def _note(root, grant, day, row, state, hits):
    with store(root) as (db, box):
        _check_permissions(root, grant)
        db.execute(
            "INSERT OR REPLACE INTO checks VALUES(?,?,?,?,?,?,?)",
            (day, grant, slot(row), int(time.time()), state, hits, pack(box, row)),
        )


def _delivery(root, grant, items):
    # Pending writes suppress all fallback. Do not retry a possibly committed
    # write just because its temporary URL has been erased.
    with store(root) as (db, _):
        counts = {}
        for row in items:
            key = slot(row)
            statuses = [
                r[0]
                for r in db.execute(
                    "SELECT state FROM queue WHERE grant_id=? AND slot=?",
                    (grant, key),
                )
            ]
            counts[key] = (
                next((s for s in statuses if s in PROTECTED), None),
                statuses.count("queued"),
            )
        return counts


def _stopped(root, grant, day):
    with store(root) as (db, _):
        # During an active search a TV may report no space or a lost login.
        # A later batch must not bypass the stop by queuing another link.
        return db.execute(
            "SELECT state FROM queue WHERE grant_id=? AND state IN "
            "('account_unavailable','no_space') AND date(created,'unixepoch','localtime')=? "
            "ORDER BY created DESC LIMIT 1",
            (grant, day),
        ).fetchone()


def _prioritize(root, grant, day, items, wait):
    delivery = _delivery(root, grant, items)
    waiting = []
    fresh = []
    hits = 0
    for row in items:
        state, queued = delivery[slot(row)]
        if state or queued:
            _note(root, grant, day, row, state or "queued", 0)
            continue
        source = source_for(root, grant, row)
        if source:
            _check_permissions(root, grant)
            if enqueue(root, grant, row, *source):
                waiting.append(row)
                hits += 1
                continue
        fresh.append(row)
    # One bounded wait shared by all previous sources. A sleeping TV must
    # never stall the independent fresh searches.
    if waiting:
        deadline = time.monotonic() + wait
        while True:
            lookup = _delivery(root, grant, waiting)
            if (
                not any(count for _, count in lookup.values())
                or time.monotonic() >= deadline
            ):
                break
            time.sleep(1)
            _check_permissions(root, grant)
        for row in waiting:
            state, queued = lookup[slot(row)]
            if state:
                _note(root, grant, day, row, state, 1)
            else:
                # Leave the reused source first in the TV queue and retain
                # only one public fallback if review has not finished yet.
                fresh.append(row)
    return fresh, hits, {slot(v) for v in waiting}


def run(root, preview=False, find=discover, *, increment=None):
    started = time.monotonic()
    event = "increment" if increment is not None else "daily"
    try:
        result = _run(root, preview, find, increment=increment)
    except Exception:
        trial.record("follow", event, "error", started=started)
        raise
    status = result.get("status")
    outcome = "ok" if status in ("done", "empty") else "warn" if status == "incomplete" else "skip"
    counts = {k: result[k] for k in ("targets", "candidates", "failed_batches") if k in result}
    trial.record("follow", event, outcome, started=started, metrics=counts)
    return result


def _run(root, preview=False, find=discover, *, increment=None):
    cfg = load(root)
    grant = cfg["grantRef"]
    if not enabled(cfg) or cfg.get("importShares") is not True:
        return dict(status="disabled")
    snap = snapshot(root, grant)
    if not snap:
        return dict(status="awaiting_tv")
    items = snap["items"]
    day = datetime.date.today().isoformat()
    if increment is not None:
        expected_day, expected_grant, followed = increment
        if (day, grant) != (expected_day, expected_grant):
            return dict(status="stale")
        items = [r for r in items if r["kind"] == "follow" and r["ref"] in followed]
    if not items:
        if not preview and increment is None:
            # The daily scan completed without work. A later follow still matters.
            with store(root) as (db, _):
                db.execute(
                    "INSERT OR IGNORE INTO runs VALUES(?,?,?,?,?)",
                    (day, int(time.time()), "done", 0, 0),
                )
        return dict(status="empty", targets=0, candidates=0)
    if not preview and not record(
        root,
        day,
        "running",
        len(items),
        0,
        True,
        grant=grant,
        items=items,
        after_daily=increment is not None,
    ):
        return dict(status="already_ran")
    hits = failures = 0
    reused = set()
    todo = items
    if not preview:
        todo = _resume(root, grant, day, items)
        if not _stopped(root, grant, day):
            todo, hits, reused = _prioritize(
                root, grant, day, todo, 25 if find is discover else 0
            )
    # Keep one show's season together so the four-target search can reuse
    # a public query. Never combine authorization, row evidence or receipts.
    groups = {}
    for request in todo:
        groups.setdefault((request["ref"], request["season"]), []).append(request)
    todo = [request for group in groups.values() for request in group]
    for start in range(0, len(todo), 4):
        batch = todo[start : start + 4]
        try:
            _check_permissions(root, grant)
            stop = None if preview else _stopped(root, grant, day)
            if stop:
                for row in batch:
                    _note(root, grant, day, row, stop[0], 0)
                continue
            links = find(batch)
            _check_permissions(root, grant)
            for index, row in enumerate(batch):
                count = int(slot(row) in reused)
                state = getattr(links, "reasons", {}).get(index, "no_match")
                for i, url, pwd in links:
                    if i != index or count >= 2:
                        continue
                    if not preview:
                        _check_permissions(root, grant)
                        if _stopped(root, grant, day) or not enqueue(
                            root, grant, row, url, pwd
                        ):
                            continue
                    count += 1
                    hits += 1
                if not preview:
                    if count:
                        state = "queued"
                    elif state == "found":
                        state = "stale"
                    _note(root, grant, day, row, state, count)
        except _QueryError:
            failures += 1
            break
        except Exception as exc:
            failures += 1
            if not preview:
                state = (
                    "network_error"
                    if isinstance(exc, (OSError, subprocess.TimeoutExpired))
                    else "search_error"
                )
                try:
                    for row in _resume(root, grant, day, batch):
                        _note(root, grant, day, row, state, 0)
                except _QueryError:
                    break
    state = "incomplete" if failures else "done"
    if not preview:
        with store(root) as (db, _):
            examined, total = db.execute(
                "SELECT count(*),sum(hits) FROM checks WHERE day=? AND grant_id=?",
                (day, grant),
            ).fetchone()
        record(root, day, state, max(examined, len(items)), total or 0)
    return dict(
        status=state,
        preview=preview,
        targets=len(items),
        candidates=hits,
        failed_batches=failures,
    )


class IncrementalReview:
    """Coalesce authenticated TV changes. Never initiate the regular daily scan."""

    def __init__(self, root, grant, find=discover):
        self.root, self.grant, self.find = root, grant, find
        self.lock = threading.Lock()
        self.latest = self.timer = None

    def clear(self):
        with self.lock:
            if self.timer:
                self.timer.cancel()
            self.timer = self.latest = None

    def notify(self, body):
        items = body["items"]
        followed = set(body.get("following", [r["ref"] for r in items]))
        keys = sorted(
            (slot(r), r["title"], r["year"])
            for r in items
            if r["kind"] == "follow" and r["ref"] in followed
        )
        if not keys:
            self.clear()
            return
        day = datetime.date.today().isoformat()
        with self.lock:
            change = (day, keys)
            if self.latest == change:
                return
            self.latest = change
            self._schedule(change, followed)

    def _schedule(self, change, followed):
        if self.timer:
            self.timer.cancel()
        self.timer = threading.Timer(20, self._check, args=(change, followed))
        self.timer.daemon = True
        self.timer.start()

    def _check(self, change, followed):
        with self.lock:
            if self.latest is not change:
                return
            self.timer = None
        day = change[0]
        try:
            _check_permissions(self.root, self.grant)
            with store(self.root) as (db, _):
                old = db.execute(
                    "SELECT status,at FROM runs WHERE day=?", (day,)
                ).fetchone()
            if not old or day != datetime.date.today().isoformat():
                return
            if old[0] == "running" and time.time() - old[1] < 7200:
                with self.lock:
                    if self.latest is change:
                        self._schedule(change, followed)
                return
            if old[0] == "done":
                run(self.root, find=self.find, increment=(day, self.grant, followed))
        except (OSError, _QueryError, ValueError):
            # The next daily scan remains independent of this optional wake-up.
            return


def brief(root, day=None):
    # Only the existing dedicated inbox session may read human-readable
    # titles. No Google/Quark account identity, grant, URL or job ID.
    thread = os.environ.get("CODEX_THREAD_ID", "")
    inbox = BASE / "inbox"
    if (
        Path.cwd().resolve() != inbox.resolve()
        or not re.fullmatch(
            r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", thread
        )
        or not (
            inbox / ".sessions" / thread / "ghosten-quark-inbox" / "SKILL.md"
        ).is_file()
    ):
        return dict(status="not_this_session")
    cfg = load(root)
    if not enabled(cfg) or cfg.get("importShares") is not True:
        return dict(status="disabled")
    grant = cfg["grantRef"]
    labels = {
        "not_aired": "尚未播出",
        "uncertain": "播期或版本未确认",
        "no_match": "没有可信候选",
        "no_evidence": "候选缺少检索证据",
        "share_expired": "原分享已失效",
        "share_denied": "无法访问分享或提取码有误",
        "no_episode": "目录未见可确认的该集",
        "incomplete_listing": "未完成目录核对",
        "invalid_data": "目录返回数据不完整",
        "network_error": "网络异常",
        "search_error": "检索服务异常",
        "queued": "等待电视核验",
        "verified": "已核验文件，未转存",
        "pending": "等待转存确认",
        "indexed": "已建立索引，媒体探测通过",
        "played": "实播出画，已确认首帧与时间线推进",
        "saved": "已转存，待索引",
        "saved_unverified": "已转存，媒体未确认",
        "no_space": "网盘空间不足",
        "account_unavailable": "账号不可用",
        "ambiguous": "写入结果不明，已停止",
        "duplicate": "已有转存记录",
        "stale": "目标或权限已变化",
        "unavailable": "未能核实目标",
        "failed": "处理失败",
    }
    report = []
    with store(root) as (db, box):
        if day is None:
            day = db.execute(
                "SELECT max(day) FROM checks WHERE grant_id=?", (grant,)
            ).fetchone()[0]
        else:
            day = datetime.date.fromisoformat(day).isoformat()
        for key, raw, state, hits in db.execute(
            "SELECT target,episode,state,hits FROM checks WHERE day=? AND grant_id=? ORDER BY rowid",
            (day, grant),
        ):
            info = unpack(box, raw)
            # RETRY_NEXT_DAY rewrites "created" to the acknowledgement time.
            # Delivery to one slot is FIFO. A second boundary between attempts
            # must not move a negative receipt after the successful fallback.
            review = [
                v[0]
                for v in db.execute(
                    "SELECT state FROM queue WHERE grant_id=? AND slot=? AND "
                    "date(created,'unixepoch','localtime')=? ORDER BY rowid",
                    (grant, key, day),
                )
            ]
            if state == "queued" and not review:
                state = "stale"
            # Only an active delivery defers to its latest TV receipt.
            # A fresh no-match/airing decision must not inherit an older
            # read-only or failed delivery on the same date.
            status = review[-1] if state == "queued" and review else state
            report.append(
                dict(
                    title=info["title"],
                    season=info["season"],
                    episode=info["episode"],
                    mode="追剧" if info["kind"] == "follow" else "仅核验",
                    decision=labels.get(state, "待复核"),
                    candidates=hits,
                    status=labels.get(status, "待复核"),
                    checks=[labels.get(v, "待复核") for v in review],
                )
            )
        _check_permissions(root, grant)
    return dict(status="ok", day=day, items=report)


def main():
    opts = argparse.ArgumentParser()
    opts.add_argument("mode", choices=("run", "status", "preview", "smoke", "brief"))
    opts.add_argument("--day", help="brief only, YYYY-MM-DD")
    options = opts.parse_args()
    mode = options.mode
    if options.day is not None and mode != "brief":
        opts.error("--day is only available with brief")
    try:
        if mode == "status":
            result = summary(DEFAULT_ROOT)
            cfg = load(DEFAULT_ROOT)
            snap = snapshot(DEFAULT_ROOT, cfg["grantRef"]) if enabled(cfg) else None
            if snap:
                if cfg.get("importShares") is True:
                    with store(DEFAULT_ROOT) as (db, _):
                        result["checks_today"] = dict(
                            db.execute(
                                "SELECT state,count(*) FROM checks WHERE grant_id=? "
                                "AND day=? GROUP BY state",
                                (cfg["grantRef"], datetime.date.today().isoformat()),
                            )
                        )
                result["snapshot_age_seconds"] = int(time.time()) - snap["at"]
                result["scope_counts"] = {
                    key: sum(r["kind"] == key for r in snap["items"])
                    for key in ("follow", "recent", "library")
                }
            else:
                result["snapshot"] = "waiting"
        elif mode == "brief":
            result = brief(DEFAULT_ROOT, options.day)
        elif mode == "smoke":
            matches = discover(
                [dict(title="隐瞒之事", year=2026, season=1, episode=12)]
            )
            result = dict(status="searched", preview=True, candidates=len(matches))
        else:
            result = run(DEFAULT_ROOT, mode == "preview")
        print(json.dumps(result, ensure_ascii=False))
        return (
            1
            if result.get("status")
            in ("incomplete", "disabled", "awaiting_tv", "not_this_session")
            else 0
        )
    except Exception as exc:
        print(json.dumps(dict(status="failed", reason=type(exc).__name__)))
        return 1


if __name__ == "__main__":
    trial.start("pc")
    try:
        raise SystemExit(main())
    finally:
        trial.stop()
