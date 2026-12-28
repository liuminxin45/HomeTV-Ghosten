"""Inject one failure into a local copy of a public, rolling media manifest.
The original stream stays untouched. No credentials or media bodies are stored.
"""

import hashlib
import json
import os
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path
from urllib.parse import urljoin, urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, build_opener

from health317 import FetchGuard, ManifestError, Progress, enough_video
from isolated_probe import (
    ORIGIN,
    Origin,
    ThreadingHTTPServer,
    available,
    media,
    monitor,
    now,
    read,
)
from real_probe import sample, startup

HOST = "english-livebkali.cgtn.com"
SECOND = "amg00405-rakutentv-cgtn-rakuten-i9tar.amagi.tv"
BACKUP = "english-livetx.cgtn.com"


class Direct(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def approved(s):
    p = urlsplit(s)
    if (
        p.scheme != "https"
        or p.netloc not in (HOST, SECOND, BACKUP)
        or p.query
        or p.fragment
        or any(c in s for c in " \\#\t\r\n")
    ):
        raise ValueError("unexpected upstream")
    return s


def relink(url, data, source=None):
    if (
        not data.startswith("#EXTM3U")
        or "#EXTINF:" not in data
        or any(
            word in data
            for word in ("#EXT-X-ENDLIST", "#EXT-X-KEY", "URI=", "#EXT-X-STREAM-INF")
        )
    ):
        raise ValueError("unsupported")

    def segment(line):
        target = approved(urljoin(url, line))
        if urlsplit(target).netloc != urlsplit(url).netloc:
            raise ValueError("segment switched origin")
        if source is None:
            return target
        key = (
            "/"
            + source
            + "/media/"
            + hashlib.sha256(target.encode()).hexdigest()
            + ".ts"
        )
        Manifest.links[key] = target
        return ORIGIN + key

    return (
        "\n".join(
            line if not line or line.startswith("#") else segment(line)
            for line in data.splitlines()
        )
        + "\n"
    ).encode()


class Manifest(Origin):
    outbound = build_opener(ProxyHandler({}), Direct())
    failure = None
    frozen = None
    experiment = "cut"
    visits = {}
    links = {}
    segments = {}
    monitors = {"a": Progress(), "b": Progress()}
    guards = {"a": FetchGuard(), "b": FetchGuard(deadline=3.5)}

    def serve_live(self, source, data):
        try:
            self.monitors[source].check(data.decode(), now())
        except ManifestError:
            self.visits["rejected"] = self.visits.get("rejected", 0) + 1
            self.send_error(503)
            return
        self.reply(data)

    def do_GET(self):
        if self.path in self.links:
            try:
                target = approved(self.links[self.path])
                with self.outbound.open(target, timeout=5) as stream:
                    data = stream.read(6 * 1024 * 1024 + 1)
                if not 10000 < len(data) <= 6 * 1024 * 1024 or data[0] != 71:
                    raise ValueError("segment")
                self.segments[hashlib.sha256(data).digest()] = self.path[1]
                self.reply(data, "video/mp2t")
            except Exception:
                self.send_error(502)
            return
        part = self.path.strip("/")
        if part in ("a.m3u", "b.m3u"):
            target = ORIGIN + "/" + part[0] + "/index.m3u8"
            self.reply(
                ('#EXTM3U\n#EXTINF:-1 tvg-id="one",LiveTest\n' + target + "\n").encode()
            )
            return
        if part not in ("a/index.m3u8", "b/index.m3u8"):
            self.send_error(404)
            return
        source = part[0]
        cls = type(self)
        cls.visits[source] = cls.visits.get(source, 0) + 1
        if source == "b" and cls.failure:
            cls.visits.setdefault("first_b_ms", round(1000 * (now() - cls.failure)))
        if cls.failure and source == "a":
            if cls.experiment == "cut":
                self.send_error(503)
                return
            if cls.experiment == "freeze" and cls.frozen:
                self.serve_live(source, cls.frozen)
                return

        def fetch():
            if cls.failure and source == "a" and cls.experiment == "slow":
                time.sleep(6)
            upstream = approved(cls.upstreams[source])
            with self.outbound.open(upstream, timeout=5) as response:
                return upstream, response.read(180000).decode()

        try:
            upstream, body = cls.guards[source].read(fetch)
            content = relink(upstream, body, source)
            if source == "a" and not cls.failure:
                cls.frozen = content
            self.serve_live(source, content)
        except ManifestError:
            cls.visits["timed_out"] = cls.visits.get("timed_out", 0) + 1
            self.send_error(503)
        except Exception as exc:
            cls.visits["error"] = getattr(exc, "code", type(exc).__name__)
            self.send_error(502)


def decoded(payload):
    if not shutil.which("ffmpeg"):
        return None
    p = subprocess.run(
        [
            "ffmpeg",
            "-nostdin",
            "-v",
            "error",
            "-protocol_whitelist",
            "pipe",
            "-f",
            "mpegts",
            "-i",
            "pipe:0",
            "-map",
            "0:v:0",
            "-an",
            "-sn",
            "-dn",
            "-threads",
            "2",
            "-progress",
            "pipe:1",
            "-f",
            "null",
            "-",
        ],
        input=payload,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        timeout=10,
    )
    return p.returncode == 0 and enough_video(p.stdout)


def exercise(root, proc, result, mode):
    loop = (root / "private-url").read_text().strip()
    for _ in range(24):
        time.sleep(0.4)
        try:
            listing = read(loop).decode().splitlines()
            if len([s for s in listing if s.startswith("#EXTINF")]) == 1:
                stream = next(s for s in listing if s.startswith("http"))
                break
        except Exception:
            pass
    else:
        raise RuntimeError("did not group")
    t = now()
    stream, body, links = startup(stream, result)
    size, first = sample(links[-1])
    result["start_ms"] = round((now() - t) * 1000)
    result["primary"] = size
    if result["decode"]:
        result["primary_decoded"] = decoded(read(links[-1], limit=6500000))
    before = body.count("#EXT-X-DISCONTINUITY\n")
    if "b" in Manifest.visits or Manifest.segments.get(first) != "a":
        result["error"] = "primary_not_active"
        return
    if mode == "clean":
        good = {first}
        while now() - t < 36:
            time.sleep(1.1)
            stream, _, nextlinks = media(stream)
            if nextlinks[-1] != links[-1]:
                size, signature = sample(nextlinks[-1])
                if Manifest.segments.get(signature) != "a":
                    return
                good.add(signature)
                links = nextlinks
        result["segments"] = len(good)
        result["ok"] = (
            len(good) >= 5
            and not Manifest.visits.get("b")
            and result.get("primary_decoded") is not False
        )
        return
    if mode == "offline":
        proc.terminate()
        proc.wait(timeout=6)
        before = now()
        try:
            media(stream)
        except OSError:
            data = (
                Manifest.outbound.open(approved(Manifest.upstreams["b"]), timeout=4)
                .read(200000)
                .decode()
            )
            media_list = relink(Manifest.upstreams["b"], data).decode().splitlines()
            address = next(
                approved(line)
                for line in reversed(media_list)
                if line and not line.startswith("#")
            )
            with Manifest.outbound.open(address, timeout=6) as response:
                chunk = response.read(6000001)
                if len(chunk) > 6000000 or (
                    response.headers.get("Content-Length")
                    and len(chunk) != int(response.headers["Content-Length"])
                ):
                    raise ValueError("incomplete segment")
            result["recovery_ms"] = round((now() - before) * 1000)
            result["direct_bytes"] = len(chunk)
            result["direct_decoded"] = decoded(chunk) if result["decode"] else None
            result["ok"] = (
                len(chunk) > 10000
                and chunk[:1] == b"G"
                and result["direct_decoded"] is not False
            )
        return
    Manifest.experiment = mode
    Manifest.failure = now()
    prev = set(links)
    while now() - Manifest.failure < 42 and proc.poll() is None:
        time.sleep(0.7)
        try:
            _, body, links = media(stream)
            if "b" in Manifest.visits:
                result["discontinuity"] = body.count("#EXT-X-DISCONTINUITY\n") > before
            if "b" not in Manifest.visits or links[-1] in prev:
                continue
            size, other = sample(links[-1])
            prev.add(links[-1])
            if Manifest.segments.get(other) != "b":
                continue
            result["verified_by_digest"] = True
            result["switch_ms"] = round((now() - Manifest.failure) * 1000)
            result["alternative"] = size
            if result["decode"]:
                result["alternate_decoded"] = decoded(read(links[-1], limit=6500000))
            result["ok"] = (
                other != first
                and result.get("alternate_decoded") is not False
                and result.get("primary_decoded") is not False
            )
            return
        except Exception as exc:
            result["last_error"] = getattr(exc, "code", type(exc).__name__)


def run(exe, mode):
    root = Path("profile").resolve()
    if available() < 76:
        return {"memory_guard": True}
    Manifest.upstreams = json.loads(Path("inputs.json").read_text())
    server = ThreadingHTTPServer(("127.0.0.1", 19536), Manifest)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    stop = threading.Event()
    result = {
        "scenario": mode,
        "ok": False,
        "decode": "--transport-only" not in sys.argv,
        "dual_host": len({urlsplit(u).netloc for u in Manifest.upstreams.values()})
        == 2,
    }
    if result["decode"] and not shutil.which("ffmpeg"):
        server.shutdown()
        server.server_close()
        raise RuntimeError("FFmpeg missing")
    with (root / "private-engine.log").open("wb") as out:
        proc = subprocess.Popen(
            [exe, "-H", str(root), "-p", str(root), "-s"],
            cwd=str(root),
            env=dict(os.environ, TOKIO_WORKER_THREADS="1", RAYON_NUM_THREADS="1"),
            stdout=out,
            stderr=subprocess.STDOUT,
        )
    try:
        threading.Thread(target=monitor, args=(proc, result, stop), daemon=True).start()
        exercise(root, proc, result, mode)
    except Exception as exc:
        result["error"] = getattr(exc, "code", type(exc).__name__)
    finally:
        stop.set()
        if proc.poll() is None:
            proc.terminate()
            proc.wait(timeout=5)
        server.shutdown()
        server.server_close()
        for guard in Manifest.guards.values():
            guard.close()
    result["visits"] = Manifest.visits
    return result


if __name__ == "__main__":
    result = run(sys.argv[1], sys.argv[2])
    (Path("profile") / "observations.json").write_text(json.dumps(result))
    print(json.dumps(result))
