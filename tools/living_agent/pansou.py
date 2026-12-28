"""Quark-only, grant-scoped read-ahead. No model, account or storage access."""

from collections import OrderedDict
import json
import os
import re
import subprocess
import tempfile
import threading
import time
import unicodedata
from urllib.parse import urlsplit

from build_pansou import PLUGINS
from source311 import Cooling
from catalog_search import safe
from follow_store import LINK
from trial_pc import log as trial


def key(text):
    return "".join(
        c for c in unicodedata.normalize("NFKC", text).casefold() if c.isalnum()
    )


def parse(payload, title):
    # Gin may write a status line even in release mode. Only consider the
    # last complete response. Never log stderr or text from a search site.
    if len(payload) > 4_200_000:
        raise ValueError
    obj = json.loads(payload.splitlines()[-1])
    if obj.get("code", 0) not in (0, 200):
        raise ValueError
    rows = (obj.get("data", obj).get("merged_by_type") or {}).get("quark") or []
    seen = set()
    matches = []
    for row in rows[:120]:
        if not isinstance(row, dict):
            continue
        url, note, pwd = row.get("url"), row.get("note"), row.get("password") or ""
        if (
            not all(type(v) is str for v in [url, note, pwd])
            or len(url) > 300
            or len(note) > 1200
        ):
            continue
        url = url.partition("?")[0].partition("#")[0]
        if (
            not LINK.fullmatch(url)
            or url in seen
            or not re.fullmatch(r"(?:[0-9a-zA-Z]{4,8})?", pwd)
        ):
            continue
        if key(title) not in key(note) or re.search(
            "总目录|合集|广告|安装包|付费|教程|小说|解说|预告片", note
        ):
            continue
        seen.add(url)
        matches.append((url, pwd, note))
        if len(matches) == 16:
            break
    return matches


def ranked(items, row):
    result = []
    for url, pwd, note in items:
        years = re.findall(r"(?<!\d)(?:19|20)\d\d(?!\d)", note)
        season = re.findall(r"(?:第\s*0*(\d+)\s*季|\bS0*(\d{1,2}))", note, re.I)
        if row["year"] and years and str(row["year"]) not in years:
            continue
        cjk = re.findall(r"第([一二三四五六七八九十])季", note)
        if (
            row["season"]
            and cjk
            and not season
            and row["season"] not in ["一二三四五六七八九十".index(v) + 1 for v in cjk]
        ):
            continue
        if (
            row["season"]
            and season
            and row["season"] not in [int(a or b) for a, b in season]
        ):
            continue
        episode = (
            re.search(r"(?:第|[Ee])0*%d(?!\d)" % row["episode"], note)
            if row["episode"]
            else False
        )
        quality = (
            2
            if re.search("1080[Pp]|1080高清", note)
            else 1
            if re.search("2160|4[Kk]", note)
            else 0
        )
        result.append((4 * bool(episode) + 3 * bool(years) + quality, url, pwd))
    result.sort(key=lambda i: -i[0])
    return [(u, p) for _, u, p in result]


def query(binary, title, stop):
    env = {
        k: v
        for k, v in os.environ.items()
        if k.upper()
        in {
            "SYSTEMROOT",
            "WINDIR",
            "TEMP",
            "TMP",
            "LOCALAPPDATA",
            "USERPROFILE",
            "LANG",
        }
    }
    for k in ("HTTP_PROXY", "HTTPS_PROXY"):
        proxy = os.environ.get(k, "")
        try:
            uri = urlsplit(proxy)
            if (
                uri.hostname in ("127.0.0.1", "localhost", "::1")
                and not uri.username
                and not uri.password
            ):
                env[k] = proxy
        except ValueError:
            pass
    env.update(
        ENABLED_PLUGINS=",".join(PLUGINS),
        CACHE_ENABLED="false",
        PLUGIN_TIMEOUT="7",
        ASYNC_RESPONSE_TIMEOUT="5",
        GIN_MODE="release",
        GOMEMLIMIT="128MiB",
        GOMAXPROCS="2",
    )
    data = json.dumps(
        dict(kw=title, src="plugin", res="merge", cloud_types=["quark"])
    ).encode()
    # Isolated, short-lived process. Temporary working directory even for plugins
    # that create cache files despite CACHE_ENABLED=false.
    with tempfile.TemporaryDirectory(prefix="gt-pan-") as cwd:
        with subprocess.Popen(
            [str(binary.resolve())],
            cwd=cwd,
            env=env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        ) as task:
            deadline = time.monotonic() + 10
            try:
                while not stop.is_set() and time.monotonic() < deadline:
                    try:
                        raw, _ = task.communicate(data, timeout=0.25)
                        if task.returncode:
                            raise ValueError
                        return parse(raw, title)
                    except subprocess.TimeoutExpired:
                        data = None
                raise TimeoutError
            finally:
                if task.poll() is None:
                    task.kill()
                    task.communicate()


class PanIndex:
    def __init__(self, root, fetch=query):
        self.binary = root / "pansou.exe"
        self.fetch = fetch
        self.health = Cooling()
        self.lock = threading.Lock()
        self.items = OrderedDict()
        self.jobs = {}

    def available(self):
        return self.binary.is_file() and not self.binary.is_symlink()

    def clear(self):
        with self.lock:
            for stop, done in self.jobs.values():
                stop.set()
                done.set()
            self.jobs.clear()
            self.items.clear()

    def sweep(self):
        now = time.monotonic()
        with self.lock:
            for k in list(self.items):
                if self.items[k][0] <= now:
                    del self.items[k]

    def start(self, title):
        if not self.available() or not safe(title) or len(key(title)) < 2:
            return "skip", None
        self.sweep()
        k = key(title)
        with self.lock:
            if k in self.items:
                return "hit", None
            if k in self.jobs:
                return "pending", self.jobs[k][1]
            if len(self.jobs) >= 2:
                return "busy", None
            if not self.health.enter():
                return "busy", None
            stop, done = threading.Event(), threading.Event()
            self.jobs[k] = (stop, done)
            threading.Thread(
                target=trial.capture(self._run),
                args=(k, title, stop, done),
                daemon=True,
                name="ghosten-pan",
            ).start()
            return "pending", done

    def _run(self, k, title, stop, done):
        started = time.monotonic()
        rows = []
        status = "error"
        try:
            rows = self.fetch(self.binary, title, stop)
            status = "ok" if rows else "skip"
        except (TimeoutError, subprocess.TimeoutExpired):
            status = "timeout"
        except Exception:
            pass
        finally:
            self.health.finish(stop.is_set() or status in ("ok", "skip"))
            with self.lock:
                if not stop.is_set():
                    self.jobs.pop(k, None)
                    if len(self.items) >= 24:
                        self.items.popitem(last=False)
                    self.items[k] = (time.monotonic() + (600 if rows else 45), rows)
                done.set()
            trial.record(
                "rescue",
                "pansou",
                "cancel" if stop.is_set() else status,
                started=started,
                metrics={"candidates": len(rows)},
            )

    def lookup(self, row, cancel):
        title = row["title"]
        primary = self._bucket(title, row, cancel)
        season = row["season"]
        if primary or cancel.is_set() or not 1 <= season <= 10:
            return primary
        # Explicit work requests alone can retry a narrower spelling when
        # the generic listing only returned other seasons.
        suffix = "第" + "一二三四五六七八九十"[season - 1] + "季"
        if suffix in title:
            return []
        return self._bucket(title + " " + suffix, row, cancel)

    def _bucket(self, title, row, cancel):
        _, done = self.start(title)
        if done is not None:
            while not done.wait(0.1):
                if cancel.is_set():
                    return []
        with self.lock:
            rows = self.items.get(key(title), (0, []))[1]
        return [] if cancel.is_set() else ranked(rows, row)
