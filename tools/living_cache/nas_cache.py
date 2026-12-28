"""Private LAN cache for Ghosten Living, Python >= 3.8, no third-party packages.

A single worker stages complete movies or finite, plain MPEG-TS VOD playlists.
Control never returns source URLs. A published object can be read only with
the same bearer secret over TLS. Never log path, headers, body or exceptions.
"""

import argparse
import dataclasses
import datetime
import errno
import hashlib
import hmac
import http.client
import io
import ipaddress
import json
import os
import re
import shutil
import socket
import ssl
import stat
import threading
import time
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urljoin, urlsplit


_trial = None


def _start_trial(root):
    """Optional helper staged beside this file. Isolated Python ignores PYTHONPATH."""
    global _trial
    import importlib.util
    try:
        helper = Path(__file__).resolve().with_name("trial_log.py")
        if helper.is_symlink() or not helper.is_file():
            return
        spec = importlib.util.spec_from_file_location("_ghosten_trial", helper)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        module.start("nas", Path(root) / "trial")
        _trial = module
    except Exception:
        # Older DSM installations must still work without the optional recorder.
        _trial = None

MIB = 1024 * 1024
GIB = 1024 * MIB
CHUNK = 128 * 1024
MAX_PENDING = 128
MAX_SEGMENTS = 4096
DAY = 86400
LAN = ipaddress.IPv4Network("192.168.0.0/24")
CST = datetime.timezone(datetime.timedelta(hours=8))
ID = r"[0-9a-f]{64}"
TS = "video/mp2t"
M3U8 = "application/vnd.apple.mpegurl"
TYPES = ("video/mp4", "video/x-matroska", "video/webm", "video/quicktime", TS)
MEDIA = re.compile(r"/v1/media/(" + ID + r")(?:/(index\.m3u8|\d{6}\.ts))?", re.ASCII)
JOB = re.compile(r"/v1/jobs/(" + ID + ")")
NETWORK_ERRORS = (http.client.HTTPException, socket.timeout, ConnectionError, socket.gaierror, ssl.SSLError)
PUBLIC_V4_BLOCKED = tuple(
    ipaddress.IPv4Network(s)
    for s in (
        "0.0.0.0/8",
        "100.64.0.0/10",
        "192.0.0.0/24",
        "192.88.99.0/24",
        "198.18.0.0/15",
        "224.0.0.0/4",
        "240.0.0.0/4",
    )
)


class Problem(Exception):
    def __init__(self, reason, code=400):
        super().__init__(reason)
        self.reason, self.code = reason, code


def require(ok, reason="unsupported", code=400):
    if not ok:
        raise Problem(reason, code)


def replace(source_path, destination):
    # Windows antivirus can briefly hold metadata during local tests.
    for attempt in range(6):
        try:
            source_path.replace(destination)
            return
        except PermissionError:
            if os.name != "nt" or attempt == 5:
                raise
            time.sleep(0.03)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def lan(host):
    try:
        ip = ipaddress.IPv4Address(host)
    except ValueError:
        return False
    return str(ip) == host and LAN.network_address < ip < LAN.broadcast_address


def public_v4(host):
    ip = ipaddress.IPv4Address(host)
    return ip.is_global and not any(ip in block for block in PUBLIC_V4_BLOCKED)


def source(value):
    require(
        isinstance(value, str)
        and 0 < len(value) <= 4096
        and re.fullmatch(r"[!-~]+", value)
        and "\\" not in value
        and "#" not in value
    )
    try:
        uri = urlsplit(value)
        host = uri.hostname or ""
        require(
            uri.scheme == "https"
            and uri.port in (None, 443)
            and uri.netloc.lower() in (host, host + ":443")
            and uri.path.startswith("/")
        )
        require(
            0 < len(host) < 254
            and "." in host
            and all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label) for label in host.split("."))
        )
        if re.fullmatch(r"[0-9.]+", host):
            require(public_v4(host))
        else:
            require(
                host.rsplit(".", 1)[1].isalpha()
                and not host.endswith((".internal", ".local", ".localhost", ".lan", ".home", ".test", ".invalid"))
            )
    except (ValueError, UnicodeError):
        raise Problem("unsupported") from None
    return uri


def durable(url):
    """Only a simple unsigned public media path may survive a process restart."""
    uri = source(url)
    return (
        not uri.query
        and re.fullmatch(r"[/A-Za-z0-9_.-]{1,512}\.(?:mp4|m4v|mkv|webm|mov|ts|m3u8)", uri.path, re.I)
        and not re.search(r"(?i)(?:token|secret|cookie|auth|sign|expires|[a-z0-9_-]{48})", uri.path)
    )


class PinnedConnection(http.client.HTTPSConnection):
    def connect(self):
        # No proxy discovery, automatic redirect, second DNS lookup or mixed
        # public/private address set. Verify the original hostname in TLS.
        infos = socket.getaddrinfo(self.host, 443, socket.AF_INET, socket.SOCK_STREAM)
        require(infos and all(public_v4(i[4][0]) for i in infos))
        raw = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            raw.settimeout(self.timeout)
            raw.connect(infos[0][4])
            self.sock = self._context.wrap_socket(raw, server_hostname=self.host)
        except BaseException:
            raw.close()
            raise


@contextmanager
def fetch(url, offset=0, validator="", end=None):
    for _ in range(4):
        uri = source(url)
        client = PinnedConnection(uri.hostname, timeout=12, context=ssl.create_default_context())
        try:
            headers = {"Accept-Encoding": "identity", "User-Agent": "Ghosten-Living-Cache/1", "Connection": "close"}
            if end is not None:
                require(validator and offset <= end < offset + MIB)
                headers.update({"Range": "bytes=%d-%d" % (offset,end), "If-Range": validator})
            elif offset:
                headers.update({"Range": "bytes=%d-" % offset, "If-Range": validator})
            try:
                client.request("GET", uri.path + ("?" + uri.query if uri.query else ""), headers=headers)
                response = client.getresponse()
            except OSError:
                raise Problem("network") from None
            with response:
                if response.status in (301, 302, 303, 307, 308):
                    loc = response.getheader("Location")
                    require(loc and len(loc) <= 4096)
                    url = urljoin(url, loc)
                    continue
                if response.status in (401, 403, 404, 410):
                    raise Problem("expired")
                require(response.status not in (408, 429) and response.status < 500, "network")
                require(response.status in (200, 206, 416))
                require(response.getheader("Content-Encoding", "identity").lower() == "identity")
                yield response, url
                return
        finally:
            client.close()
    raise Problem("unsupported")


def read(response, amount):
    try:
        return response.read(amount)
    except (OSError, http.client.HTTPException):
        raise Problem("network") from None


def length(response):
    value = response.getheader("Content-Length", "")
    require(not response.getheader("Transfer-Encoding") and re.fullmatch(r"[0-9]{1,12}", value))
    require(int(value) > 0)
    return int(value)


def fingerprint(response):
    tag = response.getheader("ETag", "")
    if re.fullmatch(r'"[!-~]{1,192}"', tag):
        return tag
    date = response.getheader("Last-Modified", "")
    return date if re.fullmatch(r"[A-Za-z0-9, :]{12,64} GMT", date) else ""


def detect(prefix):
    if len(prefix) >= 12 and prefix[4:8] == b"ftyp":
        return "video/quicktime" if prefix[8:12] == b"qt  " else "video/mp4"
    if prefix.startswith(b"\x1aE\xdf\xa3"):
        return "video/webm" if b"webm" in prefix[:128] else "video/x-matroska"
    if len(prefix) >= 564 and prefix[0] == prefix[188] == prefix[376] == 0x47:
        return TS
    raise Problem("unsupported")


def lines_for(response, prefix):
    require(response.status == 200)
    data = prefix + read(response, MIB + 1 - len(prefix))
    require(len(data) <= MIB)
    if response.getheader("Content-Length"):
        require(len(data) == length(response), "network")
    lines = [line.strip() for line in data.decode("utf-8-sig").splitlines() if line.strip()]
    require(lines and lines[0] == "#EXTM3U" and len(lines) <= 3 * MAX_SEGMENTS)
    return lines[1:]


def playlist(base, lines):
    """Parse a finite TS VOD or select a self-contained variant from a master.

    Unknown EXT tags, byte ranges, per-segment keys, DRM, maps, separate
    tracks and live media are intentionally not in the accepted language.
    """
    target = seq = duration = bandwidth = None
    segments, variants = [], []
    keys = set()
    for line in lines:
        if line.startswith("#") and not line.startswith("#EXT"):
            continue
        if not line.startswith("#"):
            uri = urljoin(base, line)
            source(uri)
            if bandwidth:
                require(len(variants) < 32)
                variants.append((bandwidth, uri))
            else:
                require(duration and len(segments) < MAX_SEGMENTS)
                segments.append((duration, uri))
            duration = bandwidth = None
            continue
        require(duration is None and bandwidth is None)
        tag, _, val = line.partition(":")
        if tag == "#EXTINF":
            duration = val.partition(",")[0]
            require(re.fullmatch(r"[0-9]{1,3}(?:\.[0-9]{1,9})?", duration) and 0 < float(duration) <= 300)
        elif tag == "#EXT-X-STREAM-INF":
            match = re.search(r"(?:^|,)BANDWIDTH=([1-9][0-9]{0,8})(?:,|$)", val)
            require(match and not re.search(r"(?:AUDIO|VIDEO|SUBTITLES|URI)=", val))
            bandwidth = int(match[1])
        else:
            require(tag not in keys)
            keys.add(tag)
            if tag == "#EXT-X-TARGETDURATION":
                require(re.fullmatch(r"[1-9][0-9]{0,2}", val))
                target = int(val)
            elif tag == "#EXT-X-MEDIA-SEQUENCE":
                require(re.fullmatch(r"[0-9]{1,12}", val))
                seq = int(val)
            elif tag == "#EXT-X-VERSION":
                require(re.fullmatch(r"[1-9][0-9]?", val))
            else:
                require(line in ("#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-INDEPENDENT-SEGMENTS", "#EXT-X-ENDLIST"))
    if variants:
        require(not segments and not duration and not bandwidth and not target and "#EXT-X-ENDLIST" not in keys)
        # Prefer a supported modest bit rate rather than picking an 8K master.
        choices = [v for v in variants if v[0] <= 10_000_000]
        return (max(choices) if choices else min(variants))[1]
    require(segments and not bandwidth and not duration and target and lines[-1] == "#EXT-X-ENDLIST")
    require(all(round(float(d)) <= target for d, _ in segments))
    return (target, seq or 0, segments)


def interval(header, size):
    if header is None:
        return (0, size)
    match = re.fullmatch(r"bytes=([0-9]{0,14})-([0-9]{0,14})", header)
    require(match and any(match.groups()), "range", 416)
    a, b = match.groups()
    start = int(a) if a else max(0, size - int(b))
    end = min(size, int(b) + 1) if (a and b) else size
    require(0 <= start < end <= size, "range", 416)
    return start, end - start


def plain_file(path, optional=False):
    try:
        info = path.lstat()
    except FileNotFoundError:
        if optional:
            return None
        raise
    require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, "storage", 503)
    return info


def encode(obj):
    return json.dumps(obj, ensure_ascii=True, separators=(",", ":"), allow_nan=False).encode("ascii")


def unique(pairs):
    out = dict(pairs)
    require(len(out) == len(pairs))
    return out


def night_time(now):
    return 1 <= datetime.datetime.fromtimestamp(now, tz=CST).hour < 7


@dataclasses.dataclass(eq=False)
class Job:
    id: str
    source_hash: str
    night: bool
    kind: str
    url: str = dataclasses.field(repr=False)
    work: str = ""
    priority: bool = False
    added: float = 0
    state: str = "queued"
    error: str = ""
    total: int = 0
    written: int = 0
    created: float = dataclasses.field(default_factory=time.time)
    used: float = dataclasses.field(default_factory=time.time)
    watched: float = 0
    after: float = 0
    attempts: int = 0
    validator: str = ""
    mime: str = ""
    sha256: str = ""
    sealed: int = 0
    changed: int = 0
    target: int = 0
    seq: int = 0
    parts: list = dataclasses.field(default_factory=list)

    def public(self):
        return {
            "id": self.id,
            "night": self.night,
            "kind": self.kind,
            "state": self.state,
            "bytes": self.written,
            "total": self.total,
            "error": self.error,
        }

    def playlist(self):
        require(self.kind == "hls" and self.parts and self.target and self.mime == TS, "integrity", 409)
        lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:3",
            "#EXT-X-TARGETDURATION:%d" % self.target,
            "#EXT-X-MEDIA-SEQUENCE:%d" % self.seq,
        ]
        for i, (duration, _, _) in enumerate(self.parts):
            lines.extend(["#EXTINF:%s," % duration, "%06d.ts" % i])
        return ("\n".join(lines) + "\n#EXT-X-ENDLIST\n").encode("ascii")


class YieldDownload(Exception):
    pass


class DiskTraffic:
    """Read-only DSM signals. A false positive merely postpones background work."""
    def __init__(self):
        self.until = self.check_at = 0
        self.last = None
        self.uncertain = True

    @staticmethod
    def transfer_process(name):
        # Hyper Backup keeps synobackupd sleeping even when no schedule exists.
        # Only workers and real disk pressure may suppress a transfer.
        return name not in (b"synobackupd", b"synobackupserv") and name.startswith(
            (b"synobackup", b"synoimgbkptool", b"synobkpworker", b"synobkpcli", b"synodatabackup")
        )

    def busy(self):
        now = time.monotonic()
        if now < self.check_at:
            return now < self.until
        self.check_at = now + 5
        try:
            # Only executable names, never arguments, credentials, files or user data.
            visible = False
            for p in Path("/proc").glob("[0-9]*/comm"):
                try:
                    name = p.read_bytes().strip().lower()
                    visible |= name in (b"init", b"systemd")
                    if self.transfer_process(name):
                        self.until = now + 60
                        break
                except OSError:
                    continue
            io = Path("/proc/diskstats").read_text().splitlines()
            counters = next(line.split() for line in io if line.split()[2] == "sda")
            ticks, reads, wait = (int(counters[i]) for i in (12, 3, 6))
            if self.last:
                stamp, before, count, prev_wait = self.last
                if (ticks - before > (now - stamp) * 800 or
                        reads - count >= 10 and wait - prev_wait > 100 * (reads - count)):
                    self.until = now + 60
            self.last = now, ticks, reads, wait
            self.uncertain = not visible
        except (OSError, IndexError, ValueError, StopIteration):
            self.uncertain = True
        return now < self.until



class ReadWindow:
    """Volatile read-only view of a specific transfer. Never persisted or
    published in ready. The downloader remains the only disk writer."""
    LIMIT = 8 * MIB

    def __init__(self, job, segments):
        self.job = job
        self.identity = job.validator
        self.segments = tuple(segments)
        self.size = job.total
        self.token = os.urandom(16).hex()
        self.marks = {}
        self.generation = 0

    def check(self, store, lease):
        j = self.job
        current = store.holds.get(lease)
        require(not store.blocked and not store.stopping and current and current[0] == j.work
                and current[1] > time.monotonic() and store.jobs.get(j.id) is j
                and store.windows.get(j.id) is self and (j.state == "ready" or
                j.state in ("downloading","queued") and j.validator == self.identity and j.url),
                "missing", 404)

    def describe(self, part):
        if self.segments:
            require(part, "missing", 404)
            if part == "index.m3u8":
                return dataclasses.replace(self.job, parts=[[d,0,0] for d,_ in self.segments]).playlist()
            require(0 <= int(part[:6]) < len(self.segments), "missing", 404)
        else:
            require(part is None, "missing", 404)

    def packet(self, store, lease, index, generation, speculative=False):
        j = self.job
        cache_key = (self.token, index)
        with store.cv:
            self.check(store, lease)
            if speculative:
                require(generation == self.generation and j.state != "ready", "busy", 409)
            if cache_key in store.hot:
                return store.hot[cache_key]
            mark = self.marks.get(index)
            url = self.segments[index][1] if self.segments else j.url
            ready = j.state == "ready"
        if ready:
            part = "%06d.ts" % index if self.segments else None
            with store.media(j.id, part) as (f, off, size, _):
                if not self.segments:
                    off, size = index * MIB, min(MIB, self.size-index*MIB)
                require(0 < size <= self.LIMIT, "unsupported", 409)
                f.seek(off)
                buf = f.read(size)
                require(len(buf) == size, "integrity", 409)
                return buf
        if mark:
            pos, size, checksum = mark
            path = store.data(j)
            require(plain_file(path).st_size >= pos + size, "integrity", 409)
            with path.open("rb") as f:
                f.seek(pos)
                buf = f.read(size)
            require(len(buf) == size and digest(buf) == checksum, "integrity", 409)
        else:
            require(store.window_io.acquire(blocking=False), "busy", 503)
            try:
                if self.segments:
                    with store.fetch(url) as (response, _):
                        size = length(response)
                        require(response.status == 200 and 564 <= size <= self.LIMIT, "unsupported", 409)
                        buf = read(response, size)
                        require(len(buf) == size and detect(buf[:4096]) == TS, "integrity", 409)
                else:
                    pos = index * MIB
                    stop = min(pos+MIB,self.size)
                    require(0 <= pos < stop, "range", 416)
                    with store.fetch(url, pos, self.identity, stop-1) as (response, _):
                        expected = "bytes %d-%d/%d" % (pos,stop-1,self.size)
                        require(response.status == 206 and response.getheader("Content-Range") == expected
                                and fingerprint(response) == self.identity and length(response) == stop-pos,
                                "integrity", 409)
                        buf = read(response, stop-pos)
                        require(len(buf) == stop-pos and (pos or detect(buf[:4096]) == "video/mp4"), "integrity", 409)
            finally:
                store.window_io.release()
        with store.cv:
            self.check(store,lease)
            if generation == self.generation:
                while store.hot and sum(map(len, store.hot.values())) + len(buf) > 24 * MIB:
                    store.hot.pop(next(iter(store.hot)))
                store.hot[cache_key] = buf
        return buf

    def prefetch(self, store, lease, index, generation):
        if not store.prefetch_io.acquire(blocking=False):
            return
        def worker():
            try:
                duration = 0
                for nxt in range(index + 1, index + (5 if self.segments else 2)):
                    if self.segments:
                        if nxt >= len(self.segments) or duration >= 12:
                            return
                        duration += float(self.segments[nxt][0])
                    elif nxt * MIB >= self.size:
                        return
                    self.packet(store, lease, nxt, generation, True)
            except (Problem, OSError, ValueError, http.client.HTTPException):
                pass  # Hints never become delivery failures.
            finally:
                store.prefetch_io.release()
        threading.Thread(target=worker,daemon=True,name="media-read-ahead").start()

    def deliver(self, store, lease, handler, part):
        with store.cv:
            self.check(store, lease)
            body = self.describe(part)
            if body is None:
                self.generation += 1
            generation = self.generation
        header = handler.headers.get("Range")
        require(len(handler.headers.get_all("Range",[])) < 2, "range",416)
        mime = M3U8 if body is not None else self.job.mime
        segment = None
        if body is None and self.segments:
            segment = int(part[:6])
            body = self.packet(store,lease,segment,generation)
        size = len(body) if body is not None else self.size
        start, count = interval(header,size)
        first = None
        if body is None and handler.command != "HEAD":
            first = self.packet(store,lease,start//MIB,generation)
        with store.cv:
            self.check(store,lease)
        handler.headers_for(206 if header else 200, count, mime,
                            "bytes %d-%d/%d" % (start,start+count-1,size) if header else None)
        if handler.command == "HEAD":
            return
        if segment is not None:
            self.prefetch(store,lease,segment,generation)
        i = -1
        while count:
            with store.cv:
                self.check(store,lease)
            if body is not None:
                chunk = body[start:start+min(count,CHUNK)]
            else:
                if i != start//MIB:
                    i = start//MIB
                    block = first if first is not None else self.packet(store,lease,i,generation)
                    first = None
                    if count > MIB:
                        self.prefetch(store,lease,i,generation)
                at = start % MIB
                chunk = block[at:at+min(count,CHUNK)]
            require(chunk,"network",503)
            handler.wfile.write(chunk)
            handler.trial_bytes += len(chunk)
            start += len(chunk)
            count -= len(chunk)


class Store:
    def __init__(self, root, quota=200 * GIB, reserve=100 * GIB, rate=8 * MIB, fetcher=fetch, bound=None):
        self.bound = bound
        self.traffic = DiskTraffic() if bound else None
        if bound:
            require(Path(root).resolve() == bound / "GhostenMedia" / "runtime" and os.path.ismount(bound)
                    and Path(root).stat().st_dev == bound.stat().st_dev and os.getuid() != 0, "storage", 503)
        self.folder = Path(root) / "objects"
        self.folder.mkdir(mode=0o700, exist_ok=True)
        require(stat.S_ISDIR(self.folder.lstat().st_mode), "storage", 503)
        self.quota, self.reserve, self.rate = quota, reserve, rate
        self.fetch = fetcher
        self.jobs, self.pins, self.readers = {}, {}, {}
        self.windows = {}
        self.hot = {}
        self.window_io = threading.BoundedSemaphore(2)
        self.prefetch_io = threading.BoundedSemaphore(1)
        self.traces = {}  # Volatile, never part of the durable source journal.
        self.cv = threading.Condition()
        self.pause_until = 0
        self.stopping = False
        self.worker = None
        self.current = None
        self.hasher = None
        self.hashed = 0
        self.holds = {}
        self.revision = int.from_bytes(os.urandom(6), "big")
        self.page_keys = None
        self.journal = self.folder / "rolling.txn"
        self.history = self.folder / "rolled.list"
        self.blocked = False
        self.location = self.folder.resolve()
        info = self.folder.lstat()
        self.identity = info.st_dev, info.st_ino
        self._check_root()
        self.suppressed = {}
        if plain_file(self.history, optional=True):
            for work in json.loads(self.history.read_bytes()):
                require(re.fullmatch(ID, work), "storage", 503)
                self.suppressed[work] = True
        self._finish_roll()
        for marker in self.folder.glob("*.removed"):
            # An interrupted cancellation never resurrects a job on reboot.
            if (
                re.fullmatch(ID, marker.stem)
                and plain_file(marker).st_size <= MIB
                and not marker.with_suffix(".json").exists()
                and json.loads(marker.read_bytes()).get("id") == marker.stem
            ):
                marker.with_suffix(".data").unlink(missing_ok=True)
                marker.unlink()
        for path in self.folder.glob("*.json"):
            if not re.fullmatch(ID, path.stem):
                continue
            require(plain_file(path).st_size <= MIB, "storage", 503)
            row = json.loads(path.read_bytes(), object_pairs_hook=unique)
            j = Job(**row)
            require(
                j.id == path.stem
                and (not j.work or re.fullmatch(ID, j.work)) and type(j.priority) is bool
                and j.state in ("queued", "downloading", "retry", "waiting_space", "failed", "ready")
                and len(j.parts) <= MAX_SEGMENTS
                and j.kind in ("hls", "file", "auto"),
                "storage",
                503,
            )
            if j.url:
                require(durable(j.url) and digest(j.url.encode()) == j.source_hash, "storage", 503)
            self.jobs[j.id] = j
            info = plain_file(self.data(j), optional=True)
            actual = info.st_size if info else 0
            if j.state == "ready":
                if j.kind == "hls":
                    # Keep segment tables on disk until this title is actually read.
                    j.parts = None
                if not info or j.total != actual or info.st_mtime_ns != j.changed or not j.sha256:
                    self._fail(j, "integrity")
            elif j.state != "failed":
                j.written = actual
                if not j.url:
                    self._fail(j, "refresh")
                elif j.state == "downloading":
                    j.state, j.error = "queued", "interrupted"
                    self.save(j)

    def data(self, j):
        return self.folder / (j.id + ".data")

    def save(self, j):
        path = self.folder / (j.id + ".json")
        temp = path.with_suffix(".new")
        payload = dict(vars(j))
        if j.parts is None:
            payload["parts"] = self._load_parts(j)
        if j.state in ("ready", "failed") or not j.url or not durable(j.url):
            payload["url"] = ""
        plain_file(temp, optional=True)
        if temp.exists():
            temp.unlink()
        with temp.open("xb") as out:
            out.write(encode(payload))
            out.flush()
            os.fsync(out.fileno())
        replace(temp, path)

    def active(self, key):
        return self.readers.get(key, 0) > 0 or self.pins.get(key, 0) > time.monotonic()

    def _delete(self, j):
        self._check_root()
        require(not self.blocked and not self.active(j.id), "active", 409)
        self._changed()
        path = self.folder / (j.id + ".json")
        plain_file(path, optional=True)
        plain_file(self.data(j), optional=True)
        marker = path.with_suffix(".removed")
        if path.exists():
            replace(path, marker)
        self.traces.pop(j.id, None)
        self.jobs.pop(j.id, None)
        self.windows.pop(j.id, None)
        self.pins.pop(j.id, None)
        if self.current is not j:
            self.data(j).unlink(missing_ok=True)
            marker.unlink(missing_ok=True)
        self.cv.notify_all()

    def cancel(self, key):
        with self.cv:
            if key in self.jobs:
                self._delete(self.jobs[key])
        return {"ok": True}

    def _atomic(self, path, value):
        tmp = path.with_suffix(".new")
        if plain_file(tmp, optional=True):
            tmp.unlink()
        with tmp.open("xb") as f:
            f.write(encode(value))
            f.flush()
            os.fsync(f.fileno())
        replace(tmp, path)
        self._sync_directory()

    def _sync_directory(self):
        if os.name == "posix":
            fd = os.open(self.folder, os.O_RDONLY | os.O_DIRECTORY)
            try:
                os.fsync(fd)
            finally:
                os.close(fd)

    def _check_root(self):
        st = self.folder.lstat()
        require(stat.S_ISDIR(st.st_mode) and self.identity == (st.st_dev, st.st_ino)
                and self.folder.resolve() == self.location, "storage", 503)
        if self.bound:
            require(st.st_uid == os.getuid() != 0 and os.path.ismount(self.bound)
                    and st.st_dev == self.bound.stat().st_dev, "storage", 503)

    def _stamp(self, path):
        st = plain_file(path, optional=True)
        if st is None:
            return None
        require(st.st_dev == self.identity[0] and (not self.bound or st.st_uid == os.getuid()), "storage", 503)
        return [st.st_ino, st.st_size, st.st_mtime_ns]

    def _snapshot(self, job):
        meta = self.folder / (job.id + ".json")
        entry, body = self._stamp(meta), self._stamp(self.data(job))
        require(entry and entry[1] <= MIB, "storage", 503)
        row = json.loads(meta.read_bytes(), object_pairs_hook=unique)
        require(row.get("id") == job.id and row.get("work") == job.work and row.get("state") == job.state
                and row.get("written") == job.written and (body[1] if body else 0) == job.written
                and (job.state != "ready" or (body and body[2] == job.changed and job.total == job.written)),
                "storage", 503)
        return [job.id, entry, body]

    def _finish_roll(self):
        """A durable per-work intention is committed before the first unlink."""
        self._check_root()
        if not plain_file(self.journal, optional=True):
            return
        self.blocked = True
        record = json.loads(self.journal.read_bytes(), object_pairs_hook=unique)
        work, rows = record["work"], record["rows"]
        require(re.fullmatch(ID, work) and rows, "storage", 503)
        pending = []
        for key, meta, data in rows:
            require(re.fullmatch(ID, key) and not self.active(key), "storage", 503)
            path = self.folder / (key + ".json")
            cur, actual = self._stamp(path), self._stamp(path.with_suffix(".data"))
            require((actual is None or actual == data) and (cur == meta or cur is None and actual is None),
                    "storage", 503)
            if cur:
                row = json.loads(path.read_bytes(), object_pairs_hook=unique)
                require(row["id"] == key and row.get("work") == work and row["state"] in ("ready", "failed"),
                        "storage", 503)
            pending.append((key, path, actual, cur))
        self.suppressed[work] = True
        self._atomic(self.history, list(self.suppressed))
        for key, path, actual, cur in pending:
            if actual:
                path.with_suffix(".data").unlink()
            if cur:
                path.unlink()
            self.jobs.pop(key, None)
            self.traces.pop(key, None)
            self.pins.pop(key, None)
        self._sync_directory()
        self.journal.unlink()
        self._sync_directory()
        self.blocked = False
        self._changed()

    def _changed(self):
        self.revision += 1
        self.page_keys = None

    def _room_left(self, job, wanted):
        self._check_root()
        used = sum(q.written for q in self.jobs.values())
        remaining = max(0, wanted - job.written)
        capacity = self.quota
        floor = self.reserve
        if self.bound:
            require(self.quota <= 4080 * GIB and self.reserve >= 2644 * GIB, "storage", 503)
        if self.bound and not job.priority:
            capacity = min(capacity, 3584 * GIB)
            floor += 128 * GIB
        free = shutil.disk_usage(self.folder).free
        # This worker is the only writer. The dedicated DSM quota also
        # bounds index/temporary overhead independently of the media cap.
        return min(capacity - used, free - floor), remaining, capacity

    def _groups(self, current):
        works = {}
        for row in self.jobs.values():
            if row.work and row.work != current.work:
                works.setdefault(row.work, []).append(row)
        live = {w for w, until in self.holds.values() if until > time.monotonic()}
        eligible = []
        for work, parts in works.items():
            if work in live or any(j is self.current or self.active(j.id)
                                   or j.state not in ("ready", "failed") for j in parts):
                continue
            size = sum(j.written for j in parts)
            if size:
                # FIFO by last addition. Viewing/touching a title is not an insertion.
                eligible.append((max(j.added or j.created for j in parts), work, size, parts))
        return sorted(eligible)

    def room(self, j, wanted, *, complete=True):
        """Called under the same lock as all read leases, only for an imminent write."""
        require(not self.blocked, "storage", 503)
        available, remaining, cap = self._room_left(j, wanted)
        require(wanted <= cap, "storage", 507)
        if available >= remaining:
            return
        require(j.work and complete and self.jobs.get(j.id) is j, "storage", 507)
        needed = remaining - available
        # If clearing every safe candidate still cannot admit this request,
        # leave all existing data intact. Never split a show to fill a gap.
        candidates = self._groups(j)
        require(sum(x[2] for x in candidates) >= needed, "space", 507)
        planned = []
        for _, work, size, parts in candidates:
            planned.append(dict(work=work, rows=[self._snapshot(x) for x in parts]))
            needed -= size
            if needed <= 0:
                break
        for group in planned:
            before, remaining, _ = self._room_left(j, wanted)
            if before >= remaining:
                return
            self._check_root()
            require(not self.blocked and not self.journal.exists(), "storage", 503)
            start = time.monotonic()
            self._atomic(self.journal, group)
            self._finish_roll()
            after, remaining, _ = self._room_left(j, wanted)
            if _trial:
                _trial.record("cache", "evict", "ok" if after > before else "warn", started=start,
                              metrics=dict(count=len(group["rows"]), bytes=min(10**12, max(0, after-before))))
            if after >= remaining:
                return
            require(after > before, "storage", 507)
        raise Problem("storage", 507)

    def hold(self, obj):
        key, work, seconds = obj.get("session"), obj.get("work"), obj.get("seconds")
        require(set(obj) == {"session", "work", "seconds"} and isinstance(key, str) and re.fullmatch(ID, key)
                and isinstance(work, str) and re.fullmatch(ID, work) and type(seconds) is int and 0 <= seconds <= 90)
        with self.cv:
            now = time.monotonic()
            self.holds = {k: v for k, v in self.holds.items() if v[1] > now}
            if seconds:
                require(key in self.holds or len(self.holds) < 128, "busy", 409)
                self.holds[key] = (work, now + seconds)
            else:
                self.holds.pop(key, None)
                if not self.holds:
                    self.hot.clear()
                    self.windows = {k:v for k,v in self.windows.items() if v.job.state in ("queued","downloading")}
            self.cv.notify_all()
        return {"ok": True}

    def window(self, j, segments=()):
        # Persist neither the upper URL nor an incomplete media path in a session.
        with self.cv:
            if not j.work or (not segments and (j.mime != "video/mp4" or not j.validator.startswith('"'))):
                self.windows.pop(j.id,None)
                return
            old = self.windows.get(j.id)
            if old and old.job is j and old.identity == j.validator and (segments or old.size == j.total):
                return
            self.windows = {k:v for k,v in self.windows.items()
                            if self.jobs.get(k) is v.job and (v.job.state in ("queued","downloading")
                            or any(w == v.job.work and exp > time.monotonic() for w,exp in self.holds.values()))}
            if len(self.windows) < 8 or j.id in self.windows:
                self.windows[j.id] = ReadWindow(j, segments)
                self._changed()

    def public_job(self, j):
        row = j.public()
        window = self.windows.get(j.id)
        if window and window.job is j and j.state in ("queued","downloading") and j.validator == window.identity:
            row["window"] = window.token
        return row

    def page(self, obj):
        cursor, rev = obj.get("cursor"), obj.get("revision")
        require(set(obj) == {"cursor", "revision"} and type(cursor) is int and cursor >= 0 and type(rev) is int)
        with self.cv:
            require(not self.blocked, "storage", 503)
            require(not cursor or rev == self.revision, "changed", 409)
            if self.page_keys is None:
                self.page_keys = list(self.jobs)
            keys = self.page_keys
            require(cursor <= len(keys))
            stop = min(len(keys), cursor + 64)
            return {"revision": self.revision, "next": stop if stop < len(keys) else 0,
                    "jobs": [self.public_job(self.jobs[key]) for key in keys[cursor:stop]]}

    def post(self, obj, trace=None):
        require(
            set(obj) <= {"id", "night", "kind", "url", "work", "priority"}
            and isinstance(obj.get("id"), str)
            and re.fullmatch(ID, obj["id"])
        )
        key, url = obj["id"], obj.get("url")
        source(url)
        kind = obj.get("kind", "auto")
        night = obj.get("night", False)
        work, priority = obj.get("work", ""), obj.get("priority", not night)
        require(kind in ("auto", "file", "hls") and type(night) is bool and type(priority) is bool
                and isinstance(work, str) and ("work" not in obj or re.fullmatch(ID, work)))
        signature = digest(url.encode())
        with self.cv:
            self._check_root()
            require(not self.blocked, "storage", 503)
            j = self.jobs.get(key)
            if j and work:
                require(j.work in ("", work), "conflict", 409)
                if not j.work or (priority and not j.priority):
                    j.work, j.priority = work, priority or j.priority
                    self.save(j)
            if work and work in self.suppressed:
                require(priority, "rolled", 409)
                self.suppressed.pop(work)
                self._atomic(self.history, list(self.suppressed))
            if j and j.state == "ready":
                return j.public()
            if j and j.state != "failed" and j.source_hash == signature:
                if j.night and not night:
                    j.night = False
                    self.save(j)
                    self.cv.notify_all()
                return j.public()
            require(not self.current or self.current.id != key, "busy", 409)
            require((j and j.state not in ("ready", "failed")) or
                    sum(x.state not in ("ready", "failed") for x in self.jobs.values()) < MAX_PENDING, "busy", 429)
            if j and (j.source_hash != signature or j.error in ("integrity", "unsupported")):
                self._delete(j)
                j = None
            if not j:
                j = Job(key, signature, night, kind, url, work=work, priority=priority)
                require(plain_file(self.data(j), optional=True) is None, "storage", 503)
            else:
                j.url, j.night, j.state, j.error, j.attempts, j.after = url, night, "queued", "", 0, 0
            self.save(j)
            self.jobs[key] = j
            self._changed()
            if trace:
                self.traces[key] = trace
            self.cv.notify_all()
            return j.public()

    def lookup(self, key=None, ready=False):
        with self.cv:
            if key:
                require(key in self.jobs, "missing", 404)
                return self.jobs[key].public()
            rows = [j.public() for j in self.jobs.values() if not ready or j.state == "ready"]
            return {"jobs": rows[:128]}

    def play(self, obj):
        key, seconds, watched = obj.get("id", ""), obj.get("seconds"), obj.get("watched", False)
        require(
            set(obj) <= {"id", "seconds", "watched"}
            and isinstance(key, str)
            and (key == "" or re.fullmatch(ID, key))
            and type(seconds) is int
            and 0 <= seconds <= 90
            and type(watched) is bool
        )
        with self.cv:
            until = time.monotonic() + seconds
            if key:
                require(key in self.jobs, "missing", 404)
                j = self.jobs[key]
                self.pins[key] = until
                if j.state == "ready":
                    now = time.time()
                    if watched or now - j.used > 300:
                        j.used = now
                        if watched:
                            j.watched = now
                        self.save(j)
            self.pause_until = until
            self.cv.notify_all()
        return {"ok": True}

    def _load_parts(self, j):
        path = self.folder / (j.id + ".json")
        require(plain_file(path).st_size <= MIB, "storage", 503)
        row = json.loads(path.read_bytes(), object_pairs_hook=unique)
        require(row["id"] == j.id and row["sha256"] == j.sha256
                and 0 < len(row["parts"]) <= MAX_SEGMENTS, "integrity", 409)
        return row["parts"]

    @contextmanager
    def media(self, key, part):
        with self.cv:
            require(not self.blocked, "storage", 503)
            j = self.jobs.get(key)
            require(j and j.state == "ready" and j.mime in TYPES, "missing", 404)
            path = self.data(j)
            info = plain_file(path, optional=True)
            if not info or info.st_size != j.total or info.st_mtime_ns != j.changed:
                self._fail(j, "integrity")
                raise Problem("integrity", 409)
            self.jobs[key].used = time.time()
            if j.kind == "hls" and j.parts is None:
                j = dataclasses.replace(j, parts=self._load_parts(j))
            if j.kind == "file":
                require(part is None, "missing", 404)
                length, pos, mime = j.total, 0, j.mime
                stream = path.open("rb")
            elif part == "index.m3u8":
                data = j.playlist()
                stream, length, pos, mime = io.BytesIO(data), len(data), 0, M3U8
            else:
                require(part and int(part[:6]) < len(j.parts), "missing", 404)
                _, pos, length = j.parts[int(part[:6])]
                require(0 <= pos < pos + length <= j.total, "integrity", 409)
                stream, mime = path.open("rb"), TS
            self.readers[key] = self.readers.get(key, 0) + 1
            j.used = time.time()
        try:
            with stream:
                yield stream, pos, length, mime
        finally:
            with self.cv:
                self.readers[key] -= 1
                if not self.readers[key]:
                    self.readers.pop(key)

    def _fail(self, j, reason):
        self._changed()
        j.error = reason
        if reason == "space":
            j.state, j.error = "waiting_space", "storage"
            j.after = time.time() + (900, 1800, 3600)[min(j.attempts, 2)]
            j.attempts = min(j.attempts + 1, 3)
        elif reason == "network" and j.attempts < 3:
            j.state = "retry"
            j.after = time.time() + (15, 60, 300)[j.attempts]
            j.attempts += 1
        else:
            j.state, j.url = "failed", ""
        self.save(j)

    def next_job(self):
        now = time.time()
        if self.blocked or self.stopping or self.pause_until > time.monotonic() or self.traffic and self.traffic.busy():
            return None
        return min(
            (
                j
                for j in self.jobs.values()
                if j.state in ("queued", "retry", "waiting_space") and j.after <= now and (not j.night or night_time(now))
            ),
            key=lambda x: (not x.priority, x.night, x.created),
            default=None,
        )

    def gate(self, j, delay=0):
        if self.traffic:
            with self.cv:
                if self.traffic.busy():
                    raise YieldDownload
        end = time.monotonic() + delay
        with self.cv:
            while True:
                if self.stopping or self.jobs.get(j.id) is not j or self.pause_until > time.monotonic():
                    raise YieldDownload
                if j.night and not night_time(time.time()):
                    raise YieldDownload
                if j.night and any(
                    not x.night and x.state in ("queued", "retry") and x.after <= time.time()
                    for x in self.jobs.values()
                ):
                    raise YieldDownload
                left = end - time.monotonic()
                if left <= 0:
                    return
                self.cv.wait(left)

    def step(self):
        with self.cv:
            j = self.next_job()
            if not j or self.current:
                return False
            self.current = j
            self.hasher = None
            self.hashed = 0
            trace = self.traces.get(j.id)
        started = time.monotonic()
        failure = ""
        try:
            with self.cv:
                j.state, j.error = "downloading", ""
                self.save(j)
            self.transfer(j)
        except YieldDownload:
            failure = "yield"
        except Problem as exc:
            failure = exc.reason
        except NETWORK_ERRORS:
            failure = "network"
        except OSError:
            failure = "storage"
        except (ValueError, UnicodeError, OverflowError):
            failure = "unsupported"
        except Exception:
            failure = "interrupted"
        finally:
            with self.cv:
                self.current = None
                if self.hasher is not None and self.hashed == j.written:
                    self.seal(j)
                self.hasher = None
                if j.id not in self.jobs:
                    self.data(j).unlink(missing_ok=True)
                    self.folder.joinpath(j.id + ".json").unlink(missing_ok=True)
                    self.folder.joinpath(j.id + ".removed").unlink(missing_ok=True)
                elif failure == "yield":
                    j.state, j.error = "queued", ""
                    self.save(j)
                elif failure:
                    self._fail(j, failure)
                self.cv.notify_all()
                if _trial:
                    cancelled = j.id not in self.jobs
                    status = ("cancel" if cancelled else "skip" if failure == "yield" else
                              "warn" if j.state in ("retry", "waiting_space") else "error" if failure else "ok")
                    reason = {"": 0, "network": 1, "expired": 2, "storage": 3, "unsupported": 4,
                              "integrity": 5, "interrupted": 6, "refresh": 7, "yield": 8, "space": 9}.get(failure, 9)
                    _trial.record("cache", "download", status, started=started, trace=trace,
                                  metrics=dict(bytes=j.written, night=int(j.night), reason=reason,
                                               attempt=j.attempts, queue=len(self.jobs)))
                    if cancelled or j.state in ("ready", "failed"):
                        self.traces.pop(j.id, None)
        return True

    def run(self):
        while not self.stopping:
            try:
                if self.step():
                    continue
            except Exception:
                # Disk or permission failure. No diagnostic contains request data.
                pass
            with self.cv:
                if not self.stopping:
                    self.cv.wait(5)

    def start(self):
        self.worker = threading.Thread(target=self.run, name="cache-worker", daemon=True)
        self.worker.start()

    def stop(self):
        with self.cv:
            self.stopping = True
            self.cv.notify_all()
        if self.worker:
            self.worker.join(15)

    def _output(self, j, offset):
        path = self.data(j)
        stream = path.open("r+b" if plain_file(path, optional=True) else "x+b")
        try:
            require(stream.seek(0, os.SEEK_END) >= offset, "integrity")
            stream.truncate(offset)
            stream.seek(0)
            hasher = hashlib.sha256()
            # Recheck all bytes covered by the latest durable checkpoint.
            if offset:
                require(0 <= j.sealed <= offset, "integrity")
                for stop in (j.sealed, offset):
                    while stream.tell() < stop:
                        block = stream.read(min(CHUNK, stop - stream.tell()))
                        require(block, "integrity")
                        hasher.update(block)
                    if stop == j.sealed and j.sealed:
                        require(hasher.hexdigest() == j.sha256, "integrity")
            self.hasher, self.hashed = hasher, offset
            j.written = offset
            self.seal(j)
            return stream
        except BaseException:
            stream.close()
            raise

    def _speed(self, j):
        if not self.traffic:
            return self.rate
        now = time.monotonic()
        viewing = bool(self.readers) or any(expiry > now for _, expiry in self.holds.values())
        limit = 2 if viewing or self.traffic.uncertain else 8 if night_time(time.time()) else 4
        return min(self.rate, limit * MIB)

    def _append(self, j, stream, response, prefix, expected, *, complete=True):
        with self.cv:
            self.gate(j)
            self.room(j, j.written + expected, complete=complete)
        remaining = expected
        last_check = j.written
        view = self.windows.get(j.id)
        start = j.written
        witness = hashlib.sha256()
        while remaining:
            self.gate(j)
            before = time.monotonic()
            buf = prefix or read(response, min(remaining, CHUNK))
            prefix = b""
            require(0 < len(buf) <= remaining, "network")
            if j.written - last_check >= 4 * MIB:
                self._check_root()
                require(shutil.disk_usage(self.folder).free >= self.reserve + len(buf), "storage")
                last_check = j.written
            require(stream.write(buf) == len(buf), "storage")
            remaining -= len(buf)
            if view:
                if view.segments:
                    witness.update(buf)
                    if not remaining and expected <= ReadWindow.LIMIT:
                        stream.flush()
                        view.marks[len(j.parts)] = (start,expected,witness.hexdigest())
                else:
                    at, rest = j.written, buf
                    while rest:
                        edge = min((at // MIB + 1)*MIB,j.total)
                        take = min(len(rest),edge-at)
                        require(take > 0,"integrity")
                        witness.update(rest[:take])
                        at += take
                        rest = rest[take:]
                        if at == edge:
                            if start % MIB == 0:
                                stream.flush()
                                view.marks[start//MIB] = (start,at-start,witness.hexdigest())
                            witness = hashlib.sha256()
                            start = at
            self.hasher.update(buf)
            self.hashed += len(buf)
            j.written += len(buf)
            if j.kind == "file" and j.written - j.sealed >= 32 * MIB:
                stream.flush()
                os.fsync(stream.fileno())
                self.save_checkpoint(j)
            with self.cv:
                rate = self._speed(j)
            self.gate(j, max(0, len(buf) / rate - (time.monotonic() - before)))

    def _playlist(self, j, description):
        target, seq, segments = description
        identity = digest(encode([target, seq, segments]))
        if identity != j.validator:
            j.parts = []
        j.kind, j.mime, j.validator, j.total = "hls", TS, identity, 0
        j.target, j.seq = target, seq
        self.window(j, segments)
        good = j.parts[-1][1] + j.parts[-1][2] if j.parts else 0
        try:
            with self._output(j, good) as stream:
                self.save_checkpoint(j)
                for duration, url in segments[len(j.parts) :]:
                    self.gate(j)
                    with self.fetch(url) as (response, _):
                        require(response.status == 200)
                        size = length(response)
                        require(564 <= size <= 64 * MIB)
                        prefix = read(response, min(size, 4096))
                        require(detect(prefix) == TS)
                        start = j.written
                        # Never evict a work for a single fragment of unknown total size.
                        # Only measure future segment lengths if the new segment needs space.
                        tail = segments[len(j.parts) + 1:]
                        with self.cv:
                            available = self._room_left(j, j.written + size)[0]
                        if tail and available < size and j.work:
                            total = j.written + size
                            for _, next_url in tail:
                                self.gate(j)
                                with self.fetch(next_url) as (probe, _):
                                    segment_size = length(probe)
                                    require(probe.status == 200 and 564 <= segment_size <= 64 * MIB)
                                    require(detect(read(probe, min(segment_size, 564))) == TS)
                                    total += segment_size
                                    require(total <= self.quota, "storage", 507)
                            with self.cv:
                                self.gate(j)
                                self.room(j, total)
                        self._append(j, stream, response, prefix, size, complete=not tail)
                        j.parts.append([duration, start, size])
                        good = j.written
                        if len(j.parts) % 8 == 0:
                            stream.flush()
                            os.fsync(stream.fileno())
                            self.save_checkpoint(j)
                stream.flush()
                os.fsync(stream.fileno())
        except BaseException:
            if j.written != good:
                with self._output(j, good):
                    pass
            raise
        require(len(j.parts) == len(segments), "integrity")
        j.total = good

    def seal(self, j):
        j.sha256, j.sealed = self.hasher.hexdigest(), self.hashed

    def save_checkpoint(self, j):
        with self.cv:
            self.gate(j)
            self.seal(j)
            self.save(j)

    def transfer(self, j):
        self.gate(j)
        if j.kind == "file" and j.validator and 0 < j.written < j.total:
            with self.fetch(j.url, j.written, j.validator) as (response, _):
                value = "bytes %d-%d/%d" % (j.written, j.total - 1, j.total)
                if (
                    response.status == 206
                    and response.getheader("Content-Range") == value
                    and fingerprint(response) == j.validator
                    and length(response) == j.total - j.written
                ):
                    self.window(j)
                    with self._output(j, j.written) as stream:
                        self._append(j, stream, response, b"", j.total - j.written)
                        stream.flush()
                        os.fsync(stream.fileno())
                    self.publish(j)
                    return
                # Never splice a new object into an old transfer. Start it
                # again if the validator or range response has changed.
        url = j.url
        for depth in range(2):
            self.gate(j)
            with self.fetch(url) as (response, base):
                require(response.status == 200)
                prefix = read(response, 4096)
                if prefix.startswith((b"#EXTM3U", b"\xef\xbb\xbf#EXTM3U")):
                    require(j.kind in ("auto", "hls"))
                    result = playlist(base, lines_for(response, prefix))
                    if isinstance(result, str):
                        require(depth == 0)
                        url = result
                        continue
                else:
                    require(depth == 0 and j.kind != "hls")
                    j.mime, j.kind = detect(prefix), "file"
                    j.validator, j.total = fingerprint(response), length(response)
                    self.window(j)
                    with self._output(j, 0) as stream:
                        self.save_checkpoint(j)
                        self._append(j, stream, response, prefix, j.total)
                        stream.flush()
                        os.fsync(stream.fileno())
                    result = None
            if result:
                self._playlist(j, result)
            self.publish(j)
            return
        raise Problem("unsupported")

    def publish(self, j):
        path = self.data(j)
        info = plain_file(path)
        require(0 < j.written == j.total == info.st_size, "integrity")
        checksum = hashlib.sha256()
        with path.open("rb") as stream:
            prefix = stream.read(4096)
            require(detect(prefix) == j.mime, "integrity")
            checksum.update(prefix)
            while True:
                self.gate(j)
                data = stream.read(CHUNK)
                if not data:
                    break
                checksum.update(data)
        end = plain_file(path)
        require(checksum.digest() == self.hasher.digest() and self.hashed == j.written, "integrity")
        require(end.st_mtime_ns == info.st_mtime_ns and end.st_size == info.st_size, "integrity")
        with self.cv:
            self.gate(j)
            j.sha256, j.changed = checksum.hexdigest(), end.st_mtime_ns
            j.state, j.error, j.url, j.validator = "ready", "", "", ""
            j.added = time.time()
            self._changed()
            j.used = time.time()
            self.save(j)
            if j.kind == "hls":
                j.parts = None


class Handler(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        pass

    def headers_for(self, code, size, mime="application/json", content_range=None):
        self.sent = True
        self.trial_code = code
        self.close_connection = True
        self.send_response_only(code)
        self.send_header("Connection", "close")
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(size))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        if mime != "application/json":
            self.send_header("Accept-Ranges", "bytes")
        if content_range:
            self.send_header("Content-Range", content_range)
        self.end_headers()

    def send_error(self, code, message=None, explain=None):
        self.headers_for(code, 0)

    def reply(self, data, status=200):
        encoded = encode(data)
        self.headers_for(status, len(encoded))
        if self.command != "HEAD":
            self.wfile.write(encoded)

    def stream(self, match):
        with self.server.store.media(match[1], match[2]) as (stream, pos, size, mime):
            header = self.headers.get("Range")
            try:
                require(len(self.headers.get_all("Range", [])) < 2, "range", 416)
                start, count = interval(header, size)
            except Problem:
                self.headers_for(416, 0, mime, "bytes */%d" % size)
                return
            stream.seek(pos + start)
            content_range = "bytes %d-%d/%d" % (start, start + count - 1, size) if header else None
            self.headers_for(206 if header else 200, count, mime, content_range)
            if self.command != "HEAD":
                while count > 0:
                    chunk = stream.read(min(count, CHUNK))
                    if not chunk:
                        self.trial_code = 503
                        return
                    self.wfile.write(chunk)
                    self.trial_bytes += len(chunk)
                    count -= len(chunk)

    def dispatch(self):
        auth = self.headers.get_all("Authorization", [])
        require(len(auth) == 1 and auth[0].isascii() and hmac.compare_digest(auth[0], self.server.auth), "denied", 403)
        require(
            self.requestline.split() == [self.command, self.path, self.request_version]
            and not self.headers.get_all("Transfer-Encoding"),
            "invalid",
        )
        self.authenticated = True
        store = self.server.store
        job = JOB.fullmatch(self.path)
        if self.command == "POST":
            sizes = self.headers.get_all("Content-Length", [])
            require(len(sizes) == 1 and re.fullmatch(r"[1-9][0-9]{0,3}", sizes[0]) and int(sizes[0]) <= 8192, "invalid")
            body = self.rfile.read(int(sizes[0]))
            require(len(body) == int(sizes[0]), "invalid")
            obj = json.loads(body.decode("utf-8"), object_pairs_hook=unique)
            require(type(obj) is dict, "invalid")
            if self.path == "/v1/page":
                self.trial_event = "query"
                return self.reply(store.page(obj))
            if self.path == "/v1/hold":
                self.trial_event = "priority"
                return self.reply(store.hold(obj))
            if self.path == "/v1/jobs":
                self.trial_event = "submit"
                return self.reply(store.post(obj, _trial.header(self.headers) if _trial else None))
            if self.path == "/v1/play":
                self.trial_event = 'priority'
                return self.reply(store.play(obj))
        elif self.command == "DELETE":
            if job:
                self.trial_event = 'cancel'
                return self.reply(store.cancel(job[1]))
        elif self.command in ("GET", "HEAD"):
            self.trial_event = 'query'
            if self.path == "/v1/health":
                self.trial_event = 'health'
                return self.reply({"ok": True, "version": 1, "rolling": 1})
            if self.path in ("/v1/jobs", "/v1/ready"):
                return self.reply(store.lookup(ready=self.path == "/v1/ready"))
            if job:
                return self.reply(store.lookup(key=job[1]))
            if self.path.startswith("/v1/window/"):
                self.trial_event = "window"
                match = MEDIA.fullmatch(self.path.replace("/v1/window/","/v1/media/",1))
                leases = self.headers.get_all("X-Ghosten-Session",[])
                tokens = self.headers.get_all("X-Ghosten-Window",[])
                require(match and len(leases)==1 and len(tokens)==1 and re.fullmatch(ID,leases[0]),
                        "denied",403)
                with store.cv:
                    window = store.windows.get(match[1])
                    require(window and tokens[0].isascii() and hmac.compare_digest(tokens[0],window.token),
                            "missing",404)
                try:
                    return window.deliver(store,leases[0],self,match[2])
                except NETWORK_ERRORS:
                    raise Problem("network",503) from None
            media = MEDIA.fullmatch(self.path)
            if media:
                self.trial_event = 'stream'
                return self.stream(media)
        raise Problem("missing", 404)

    def perform(self):
        self.sent = self.authenticated = False
        self.trial_code, self.trial_event, self.trial_bytes = 503, "request", 0
        started = time.monotonic()
        try:
            self.dispatch()
        except Problem as e:
            if not self.sent:
                self.reply({"error": e.reason}, e.code)
        except (TypeError, ValueError, RecursionError):
            if not self.sent:
                self.reply({"error": "invalid"}, 400)
        except OSError:
            if not self.sent:
                self.reply({"error": "storage"}, 503)
            else:
                self.trial_code = 499
        finally:
            if _trial:
                _trial.http("cache", self.trial_event, self.trial_code, started,
                            self.headers if self.authenticated else None, bytes=self.trial_bytes)

    do_HEAD = do_GET = do_POST = do_DELETE = perform


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address, store, tls, token):
        self.loopback = address[0] == "127.0.0.1"
        require(self.loopback or lan(address[0]))
        require(re.fullmatch(ID, token))
        self.store = store
        self.tls = tls
        self.auth = "Bearer " + token
        self.slots = threading.BoundedSemaphore(6)
        super().__init__(address, Handler)

    def verify_request(self, request, address):
        return address[0] == "127.0.0.1" if self.loopback else lan(address[0])

    def process_request(self, request, address):
        if not self.slots.acquire(blocking=False):
            return self.shutdown_request(request)
        try:
            super().process_request(request, address)
        except Exception:
            self.slots.release()
            raise

    def process_request_thread(self, request, address):
        try:
            request.settimeout(10)
            with self.tls.wrap_socket(request, server_side=True) as stream:
                stream.settimeout(20)
                self.finish_request(stream, address)
        except Exception:
            # A TLS disconnect or malformed input must never print request data.
            pass
        finally:
            request.close()
            self.slots.release()


def settings(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument("--bind", default="192.168.0.250")
    parser.add_argument("--port", type=int, default=18766)
    parser.add_argument("--quota-gib", type=int, default=200)
    parser.add_argument("--reserve-gib", type=int, default=100)
    parser.add_argument("--rate-mib", type=int, default=8)
    parser.add_argument("--media-volume", type=Path)
    args = parser.parse_args(argv)
    if not lan(args.bind) or not 1024 <= args.port <= 65535:
        parser.error("Expected a private home LAN address and unprivileged port")
    if not (1 <= args.quota_gib <= 4096 and 1 <= args.reserve_gib <= 4096 and 1 <= args.rate_mib <= 128):
        parser.error("Out of bounds")
    return args


def start_server(options):
    root = options.root
    for name in ("server.crt", "server.key", "token.txt"):
        require(plain_file(root / name).st_size <= 65536)
    token = (root / "token.txt").read_text(encoding="ascii").strip()
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.minimum_version = ssl.TLSVersion.TLSv1_2
    tls.load_cert_chain(str(root / "server.crt"), str(root / "server.key"))
    store = Store(root, options.quota_gib * GIB, options.reserve_gib * GIB, options.rate_mib * MIB, bound=options.media_volume)
    for attempt in range(61):
        try:
            return Server((options.bind, options.port), store, tls, token)
        except OSError as exc:
            if exc.errno != errno.EADDRNOTAVAIL or attempt == 60:
                raise
            time.sleep(3)


@contextmanager
def exclusive(root):
    # Acquire before scanning data. Double starts must not reschedule the
    # existing worker or repair its in-flight files.
    if os.name == "posix":
        import fcntl

        with (root / "server.key").open("rb") as handle:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            yield
    else:
        yield


if __name__ == "__main__":
    os.umask(0o077)
    try:
        config = settings()
        with exclusive(config.root), start_server(config) as server:
            _start_trial(config.root)
            server.store.start()
            try:
                server.serve_forever()
            finally:
                server.store.stop()
                if _trial:
                    _trial.stop()
    except Exception:
        raise SystemExit("Living cache failed to start or stopped unexpectedly") from None
