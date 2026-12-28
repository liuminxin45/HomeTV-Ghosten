"""Ghosten trial protocol v1. Python >=3.8, stdlib only, off the request path.

Only service entry points call start(). Libraries and tests are silent by default.
A record contains constants, bounded numbers and an optional ephemeral trace ID.
"""

import atexit
import contextlib
import contextvars
import datetime
import functools
import json
import math
import os
from pathlib import Path
import queue
import re
import secrets
import stat
import threading
import time


EVENTS = {
    "video": {"catalog", "search", "login", "account", "switch", "tunnel", "embedded", "detail", "resolve", "render", "later", "favorite", "history", "resume"},
    "music": {"catalog", "login", "auth", "account", "resolve", "listen", "immersive", "skip"},
    "display": {"present"},
    "lab": {"guard", "preview", "probe", "session", "queue", "install", "hardware"},
    "trial": {"dropped", "service"},
    "agent": {"capabilities", "admin", "commands", "visual", "profile", "request"},
    "index": {"batch", "identify", "result"},
    "ai": {
        "identify",
        "catalog",
        "follow",
        "voice",
        "rescue",
        "other",
        "search_api",
        "film_index",
        "film_sources",
        "research_api",
    },
    "voice": {"session", "connect", "tool"},
    "rescue": {"start", "poll", "ack", "cancel", "discover", "warm", "pansou", "anynab"},
    "follow": {"daily", "increment", "exchange"},
    "cache": {
        "submit",
        "query",
        "priority",
        "cancel",
        "stream",
        "window",
        "download",
        "evict",
        "health",
        "request",
    },
    "release": {"publish", "verify", "manifest", "apk", "request"},
}
METRICS = {
    "scene",
    "period_us",
    "max_gap_us",
    "over_budget",
    "over_33ms",
    "intervals",
    "fps",
    "p95_us",
    "http",
    "count",
    "bytes",
    "queue",
    "attempt",
    "night",
    "reason",
    "turns",
    "tools",
    "ready_ms",
    "partial_ms",
    "final_ms",
    "audio_ms",
    "targets",
    "candidates",
    "failed_batches",
}
STATUSES = {"ok", "error", "timeout", "cancel", "skip", "start", "warn"}
SOURCES = {"pc", "nas", "release"}
TRACE = re.compile(r"[0-9a-f]{16}")
FILE = re.compile(r"trial-([0-9]{8})-([0-9]{6})\.jsonl")
VOLUME = 1024 * 1024
MAX_VOLUMES = 8
MAX_AGE = 7
_context = contextvars.ContextVar("living-trace", default=None)
_active = None


def header(headers):
    try:
        values = headers.get_all("X-Trial-Trace", [])
        return values[0] if len(values) == 1 and TRACE.fullmatch(values[0]) else None
    except Exception:
        return None


@contextlib.contextmanager
def bound(trace):
    token = _context.set(
        trace if type(trace) is str and TRACE.fullmatch(trace) else None
    )
    try:
        yield
    finally:
        _context.reset(token)


def current():
    return _context.get()


def capture(fn):
    """Carry just a validated trace (no request body or credentials) to a new worker."""
    trace = current()

    @functools.wraps(fn)
    def call(*args, **kwargs):
        with bound(trace):
            return fn(*args, **kwargs)

    return call


def _safe(path, directory=False):
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    if stat.S_ISLNK(info.st_mode) or (getattr(info, "st_file_attributes", 0) & 0x400):
        raise ValueError("link")
    if directory:
        if not stat.S_ISDIR(info.st_mode):
            raise ValueError("directory")
    elif not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
        raise ValueError("file")
    return info


def _open(path, flags):
    _safe(path)
    fd = os.open(
        str(path),
        flags | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_BINARY", 0),
        0o600,
    )
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise ValueError("unsafe sink")
        if os.name == "posix":
            os.fchmod(fd, 0o600)
        return fd
    except BaseException:
        os.close(fd)
        raise


@contextlib.contextmanager
def _locked(directory):
    # Fast non-blocking process lock with a bounded retry on the writer only.
    if _safe(directory.parent, True) is None:
        directory.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    directory.mkdir(mode=0o700, exist_ok=True)
    _safe(directory, True)
    if os.name == "posix":
        directory.chmod(0o700)
    fd = _open(directory / ".trial.lock", os.O_RDWR)
    try:
        for i in range(25):
            try:
                if os.name == "nt":
                    import msvcrt

                    msvcrt.locking(fd, msvcrt.LK_NBLCK, 1)
                else:
                    import fcntl

                    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if i == 24:
                    raise
                time.sleep(0.01)
        yield
    finally:
        os.close(fd)


class Volumes:
    """All modifications are serialized, including independent CLI publishers."""

    def __init__(self, directory, limit=VOLUME):
        self.directory = Path(directory)
        self.limit = limit

    def write(self, now, lines):
        day = datetime.datetime.fromtimestamp(now, datetime.timezone.utc).date()
        oldest = day - datetime.timedelta(days=MAX_AGE - 1)
        stamp = day.strftime("%Y%m%d")
        with _locked(self.directory):
            owned = []
            last = -1
            for item in self.directory.iterdir():
                match = FILE.fullmatch(item.name)
                if not match:
                    continue
                try:
                    date_text = match[1]
                    dt = datetime.date(
                        int(date_text[:4]), int(date_text[4:6]), int(date_text[6:8])
                    )
                    info = _safe(item)
                    if info is None:
                        continue
                except ValueError:
                    continue
                if dt < oldest:
                    item.unlink()
                else:
                    owned.append((item, info.st_size))
                    if dt == day:
                        last = max(last, int(match[2]))
            # Count future-stamped files against the quota after a clock reset,
            # but always write to the current UTC day.
            owned.sort(
                key=lambda f: (f[0].name.startswith("trial-" + stamp + "-"), f[0].name)
            )
            while (
                len(owned) > MAX_VOLUMES
                or sum(n for _, n in owned) > MAX_VOLUMES * self.limit
            ):
                owned.pop(0)[0].unlink()
            current_file = None
            if owned and owned[-1][0].name.startswith("trial-" + stamp + "-"):
                candidate, n = owned[-1]
                if n == 0:
                    current_file = candidate
                elif n < self.limit:
                    with candidate.open("rb") as f:
                        f.seek(-1, 2)
                        if f.read(1) == b"\n":
                            current_file = candidate
            pos = 0
            while pos < len(lines):
                if current_file is None or owned[-1][1] + len(lines[pos]) > self.limit:
                    if len(lines[pos]) > self.limit:
                        raise ValueError("oversized record")
                    while len(owned) >= MAX_VOLUMES:
                        owned.pop(0)[0].unlink()
                    last += 1
                    if last > 999999:
                        raise ValueError("too many volumes")
                    current_file = self.directory / (
                        "trial-%s-%06d.jsonl" % (stamp, last)
                    )
                    owned.append((current_file, 0))
                used = owned[-1][1]
                body = bytearray()
                while (
                    pos < len(lines)
                    and used + len(body) + len(lines[pos]) <= self.limit
                ):
                    body.extend(lines[pos])
                    pos += 1
                fd = _open(current_file, os.O_WRONLY | os.O_APPEND)
                with os.fdopen(fd, "ab") as f:
                    if os.fstat(f.fileno()).st_size != used:
                        raise ValueError("size changed")
                    f.write(body)
                owned[-1] = (current_file, used + len(body))


def _valid_number(n, maximum=10**12):
    return type(n) in (float, int) and 0 <= n <= maximum and math.isfinite(n)


class Recorder:
    def __init__(
        self,
        source,
        directory,
        *,
        build=1,
        size=512,
        sweep=600,
        clock=time.time,
        limit=VOLUME,
    ):
        if (
            source not in SOURCES
            or type(build) is not int
            or not 1 <= build <= 2147483647
        ):
            raise ValueError("unknown process")
        self.source = source
        self.build = build
        self.run = secrets.token_hex(8)
        self.seq = 0
        self.clock = clock
        self.files = Volumes(directory, limit)
        self.queue = queue.Queue(maxsize=size)
        self.sweep = sweep
        self.closed = threading.Event()
        self.lock = threading.Lock()
        self.lost = 0
        self.writer = threading.Thread(
            target=self._drain, daemon=True, name="trial-" + source
        )
        self.writer.start()

    def record(self, module, event, status="ok", *, ms=None, trace=None, metrics=None):
        try:
            if (
                type(module) is not str
                or type(event) is not str
                or type(status) is not str
                or event not in EVENTS.get(module, ())
                or status not in STATUSES
            ):
                return False
            item = dict(
                ts=int(self.clock() * 1000), module=module, event=event, status=status
            )
            if ms is not None:
                if not _valid_number(ms, 604800000):
                    return False
                item["ms"] = round(ms)
            if trace is None:
                trace = current()
            if type(trace) is str and TRACE.fullmatch(trace):
                item["trace"] = trace
            if metrics is not None:
                if type(metrics) is not dict or len(metrics) > 24:
                    return False
                if not all(
                    type(k) is str and k in METRICS and _valid_number(v)
                    for k, v in metrics.items()
                ):
                    return False
                if metrics:
                    item["metrics"] = metrics.copy()
            with self.lock:
                if self.closed.is_set():
                    return False
                try:
                    self.queue.put_nowait(item)
                except queue.Full:
                    self.lost += 1
                    return False
            return True
        except Exception:
            return False

    def _line(self, row):
        self.seq += 1
        obj = dict(
            v=1, source=self.source, build=self.build, run=self.run, seq=self.seq, **row
        )
        return (json.dumps(obj, separators=(",", ":"), allow_nan=False) + "\n").encode(
            "ascii"
        )

    def _save(self, rows):
        with self.lock:
            lost, self.lost = self.lost, 0
        try:
            now = self.clock()
            lines = [self._line(item) for item in rows]
            if lost:
                lines.append(
                    self._line(
                        dict(
                            ts=int(now * 1000),
                            module="trial",
                            event="dropped",
                            status="warn",
                            metrics=dict(count=min(lost, 10**12)),
                        )
                    )
                )
            self.files.write(now, lines)
        except Exception:
            with self.lock:
                self.lost += lost + len(rows)

    def _drain(self):
        self._save([])
        while True:
            if self.closed.is_set() and self.queue.empty():
                self._save([])
                return
            try:
                item = self.queue.get(timeout=self.sweep)
            except queue.Empty:
                self._save([])
                continue
            if item is None:
                continue
            rows = [item]
            self.closed.wait(0.075)
            while len(rows) < 96:
                try:
                    item = self.queue.get_nowait()
                except queue.Empty:
                    break
                if item is not None:
                    rows.append(item)
            self._save(rows)

    def close(self):
        with self.lock:
            if not self.closed.is_set():
                self.closed.set()
                with contextlib.suppress(queue.Full):
                    self.queue.put_nowait(None)
        self.writer.join(3)


def start(source, directory=None):
    """Start once at a process entry point; never from a module import."""
    global _active
    if _active is not None:
        return
    try:
        if directory is None:
            directory = (
                Path(os.environ["LOCALAPPDATA"]) / "GhostenTV" / "trial" / source
            )
        _active = Recorder(source, directory)
        atexit.register(stop)
        record("trial", "service", "start")
    except Exception:
        pass


def stop():
    global _active
    if _active is not None:
        record("trial", "service")
        _active.close()
        _active = None


def record(module, event, status="ok", *, started=None, **fields):
    try:
        if _active is not None:
            if started is not None:
                fields["ms"] = min(
                    604800000, max(0, (time.monotonic() - started) * 1000)
                )
            return _active.record(module, event, status, **fields)
    except Exception:
        pass
    return False


def http(module, event, code, started, headers, **metrics):
    status = (
        "ok"
        if 200 <= code < 400 or code == 101
        else (
            "timeout"
            if code in (408, 504)
            else "warn"
            if code in (409, 429)
            else "error"
        )
    )
    return record(
        module,
        event,
        status,
        started=started,
        trace=header(headers),
        metrics=dict(http=code, **metrics),
    )
